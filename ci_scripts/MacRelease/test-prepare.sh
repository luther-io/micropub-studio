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
            */commits/main*) if [[ $scenario == stale ]]; then echo changed; else echo "$GITHUB_SHA"; fi ;;
            */matching-refs/*) if [[ $scenario == tag ]]; then echo refs/tags/v0.1.0-17; fi ;;
            */releases*) if [[ $scenario == existing ]]; then echo v0.1.0-17; fi ;;
            *) exit 1 ;;
        esac ;;
    "gh release")
        [[ $2 == create && $3 == v0.1.0-17 && -f $4 && -f $5 &&
           $* == *" --draft --target $GITHUB_SHA "* && $* == *" --generate-notes"* ]]
        cd "$(dirname "$4")"
        shasum -a 256 -c "$5" ;;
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
    bash "$here/prepare.sh" "$tmp/stapled.zip" "${3:-17}" "$2"
}
run verify verify
[[ $(<"$tmp/calls") != *"gh release"* ]]
run draft draft
calls=$(<"$tmp/calls")
[[ $calls == *"codesign --verify --deep --strict"* && $calls == *"xcrun stapler validate"* &&
   $calls == *"spctl --assess --type execute"* && $calls == *"gh release create"* ]]

for test in dirty stale tag existing codesign xcrun spctl wrongBuild wrongExtension; do
    number=17
    if [[ $test == wrongBuild ]]; then number=18; fi
    if [[ $test == wrongExtension ]]; then
        plutil -replace CFBundleVersion -string 16 "$extension/Contents/Info.plist"
        ditto -c -k --keepParent "$app" "$tmp/stapled.zip"
    fi
    if run "$test" draft "$number" > "$tmp/log" 2>&1 || [[ $(<"$tmp/calls") == *"gh release"* ]]; then
        echo "Unexpected success or attempted release: $test" >&2
        exit 1
    fi
done
echo "Mac release verification and draft fixtures passed."
