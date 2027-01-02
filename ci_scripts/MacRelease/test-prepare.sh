#!/bin/bash
# Exercise the real plist checks, ZIP round-trip and checksum without Apple or GitHub access.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/studio-fixture.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export RUNNER_TEMP=$tmp GITHUB_REF=refs/heads/main GITHUB_REPOSITORY=luther-io/micropub-studio
export GITHUB_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
unset GH_TOKEN GITHUB_TOKEN

cat > "$tmp/mock" <<'MOCK'
#!/bin/bash
set -eu
tool=$(basename "$0")
echo "$tool $*" >> "$RUNNER_TEMP/calls"
case "$tool $1" in
    "git rev-parse") echo "$GITHUB_SHA" ;;
    "git status") if [[ $scenario == dirty ]]; then echo " M file"; fi ;;
    "gh api")
        case "$*" in
            */commits/main*)
                if [[ $scenario == stale || ($scenario == moved && -f $RUNNER_TEMP/staged) ]]; then
                    echo changed
                else
                    echo "$GITHUB_SHA"
                fi ;;
            */commits/v0.1.0-17*) if [[ $scenario == conflict ]]; then echo changed; else echo "$GITHUB_SHA"; fi ;;
            */matching-refs/*) if [[ $scenario == tag ]]; then echo refs/tags/v0.1.0-17; fi ;;
            *" --method PATCH "*)
                [[ $* == *"/releases/123 -F draft=false -f make_latest=true "* ]]
                echo "https://github.com/$GITHUB_REPOSITORY/releases/tag/v0.1.0-17" ;;
            */releases*target_commitish*) cat "$RUNNER_TEMP/staged" ;;
            */releases*)
                case $scenario in
                    existing) printf 'v0.1.0-17\ttrue\tfalse\n' ;;
                    duplicate|conflict) printf 'v0.1.0-17\tfalse\tfalse\n' ;;
                    rollback) printf 'v0.1.0-100\tfalse\tfalse\n' ;;
                    resetBuild) printf 'v0.0.9-200\tfalse\tfalse\n' ;;
                    newerVersion) printf 'v0.2.0-1\tfalse\tfalse\n' ;;
                    publish) printf 'v0.1.0-9\tfalse\tfalse\nv0.0.9-8\tfalse\tfalse\nv0.2.0-18\tfalse\ttrue\n' ;;
                esac ;;
            *) exit 1 ;;
        esac ;;
    "gh release")
        [[ $2 == create && $3 == v0.1.0-17 && -f $4 && -f $5 &&
           $* == *" --draft --target $GITHUB_SHA "* && $* == *" --generate-notes"* ]]
        cd "$(dirname "$4")"
        shasum -a 256 -c "$5"
        zip=$(basename "$4")
        digest=$(shasum -a 256 "$4")
        checksum=$(shasum -a 256 "$5")
        if [[ $scenario == corrupt ]]; then checksum=bad; fi
        printf '123\t%s\t%s:uploaded:sha256:%s,%s.sha256:uploaded:sha256:%s\n' \
            "$GITHUB_SHA" "$zip" "${digest%% *}" "$zip" "${checksum%% *}" > "$RUNNER_TEMP/staged" ;;
    "codesign --verify"|"xcrun stapler"|"spctl --assess") [[ $scenario != "$tool" ]] ;;
    *) exit 1 ;;
esac
MOCK
chmod +x "$tmp/mock"
for tool in git gh codesign xcrun spctl; do ln -s "$tmp/mock" "$tmp/$tool"; done
export PATH="$tmp:$PATH"

# A delayed approval must stop the job before the Apple download step.
export scenario=stale
if bash "$here/check-source.sh" > "$tmp/log" 2>&1; then
    echo "Stale dispatch passed preflight." >&2
    exit 1
fi
[[ $(<"$tmp/log") == *"expected a clean checkout"* ]]
export scenario=current
bash "$here/check-source.sh"

app="$tmp/Micropub Studio.app"
extension="$app/Contents/PlugIns/Share.appex"
for bundle in "$app" "$extension"; do
    mkdir -p "$bundle/Contents"
    info="$bundle/Contents/Info.plist"
    id=io.luther.mpcms-studio
    if [[ $bundle == "$extension" ]]; then id+=.share; fi
    plutil -create xml1 "$info"
    plutil -insert CFBundleIdentifier -string "$id" "$info"
    plutil -insert CFBundleVersion -string 17 "$info"
    plutil -insert CFBundleShortVersionString -string 0.1.0 "$info"
done
ditto -c -k --keepParent "$app" "$tmp/stapled.zip"

run() {
    export scenario=$1
    : > "$tmp/calls"
    rm -f "$tmp/staged"
    bash "$here/prepare.sh" "$tmp/stapled.zip" "${3:-17}" "$2"
}
export GITHUB_EVENT_NAME=workflow_dispatch
run verify verify
[[ $(<"$tmp/calls") != *"gh release"* && $(<"$tmp/calls") != *PATCH* ]]
run draft draft
calls=$(<"$tmp/calls")
[[ $calls == *"codesign --verify --deep --strict"* && $calls == *"xcrun stapler validate"* &&
   $calls == *"spctl --assess --type execute"* && $calls == *"gh release create"* && $calls != *PATCH* ]]
if run manual publish > "$tmp/log" 2>&1; then exit 1; fi
[[ $(<"$tmp/calls") != *"gh release"* && $(<"$tmp/calls") != *PATCH* ]]

export GITHUB_EVENT_NAME=status
run publish publish
[[ $(<"$tmp/calls") == *"gh release create"*"--method PATCH"* ]]
run duplicate publish
[[ $(<"$tmp/calls") != *"gh release"* && $(<"$tmp/calls") != *PATCH* ]]
for test in corrupt moved; do
    if run "$test" publish > "$tmp/log" 2>&1; then exit 1; fi
    [[ $(<"$tmp/calls") == *"gh release create"* && $(<"$tmp/calls") != *PATCH* ]]
done

for test in dirty stale tag existing rollback resetBuild newerVersion conflict codesign xcrun spctl wrongBuild wrongExtension; do
    number=17
    if [[ $test == wrongBuild ]]; then number=18; fi
    if [[ $test == wrongExtension ]]; then
        plutil -replace CFBundleVersion -string 16 "$extension/Contents/Info.plist"
        ditto -c -k --keepParent "$app" "$tmp/stapled.zip"
    fi
    if run "$test" publish "$number" > "$tmp/log" 2>&1 || [[ $(<"$tmp/calls") == *"gh release"* || $(<"$tmp/calls") == *PATCH* ]]; then
        echo "Unexpected success or attempted release: $test" >&2
        exit 1
    fi
done
echo "Mac release verification, draft and publication fixtures passed."
