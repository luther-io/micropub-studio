#!/bin/bash
set -euo pipefail

fail() { echo "Mac release: $*" >&2; exit 1; }

verify_app() {
    local app=$1 info="$1/Contents/Info.plist" ext
    [[ -d $app && ! -L $app ]] || fail "Expected a single Mac application."
    [[ $(plutil -extract CFBundleIdentifier raw -o - "$info") == io.luther.mpcms-studio ]] || fail "Unexpected app."
    [[ $(plutil -extract CFBundleVersion raw -o - "$info") == "$build" ]] || fail "Unexpected build."
    version=$(plutil -extract CFBundleShortVersionString raw -o - "$info")
    [[ $version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "Invalid version."
    local extensions=("$app"/Contents/PlugIns/*.appex/Contents/Info.plist)
    [[ ${#extensions[@]} == 1 && -f ${extensions[0]} ]] || fail "Expected one Share extension."
    ext=${extensions[0]}
    [[ $(plutil -extract CFBundleIdentifier raw -o - "$ext") == io.luther.mpcms-studio.share &&
       $(plutil -extract CFBundleVersion raw -o - "$ext") == "$build" &&
       $(plutil -extract CFBundleShortVersionString raw -o - "$ext") == "$version" ]] || fail "Share extension mismatch."

    codesign --verify --deep --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute "$app"
}

check_source() {
    [[ $GITHUB_REPOSITORY == luther-io/micropub-studio && $GITHUB_REF == refs/heads/main &&
       $GITHUB_SHA =~ ^[0-9a-f]{40}$ ]] || fail "Expected the Studio main branch."
    local head changes remote
    head=$(git rev-parse HEAD)
    changes=$(git status --porcelain)
    remote=$(gh api "repos/$GITHUB_REPOSITORY/commits/main" --jq .sha)
    [[ -z $changes && $head == "$GITHUB_SHA" && $remote == "$head" ]] || fail "Expected a clean checkout of current main."
}

archive=${1:?Expected archive}
build=${2:?Expected build number}
mode=${3:?Expected verify or draft}
[[ $build =~ ^[1-9][0-9]*$ && ($mode == verify || $mode == draft) ]] || fail "Invalid build or mode."
check_source
work=$(mktemp -d "${RUNNER_TEMP:?}/studio.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
ditto -x -k "$archive" "$work/source"
apps=("$work"/source/*.app)
[[ ${#apps[@]} == 1 ]] || fail "Multiple apps in the archive."
verify_app "${apps[0]}"

tag="v$version-$build"
zip="MicropubStudio-$version-$build.zip"
ditto -c -k --keepParent "${apps[0]}" "$work/$zip"
ditto -x -k "$work/$zip" "$work/check"
verify_app "$work/check/$(basename "${apps[0]}")"
(
    cd "$work"
    shasum -a 256 "$zip" > "$zip.sha256"
    shasum -a 256 -c "$zip.sha256"
    cat "$zip.sha256"
)
echo "Verified $tag from $GITHUB_SHA."
if [[ $mode == verify ]]; then
    echo "Verification only. No release created."
    exit 0
fi

check_source
refs=$(gh api "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/$tag" --jq '.[].ref')
releases=$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases?per_page=100" --jq '.[].tag_name')
if [[ $'\n'$refs$'\n' == *$'\n'"refs/tags/$tag"$'\n'* || $'\n'$releases$'\n' == *$'\n'"$tag"$'\n'* ]]; then
    fail "Tag or release already exists for $tag."
fi
gh release create "$tag" "$work/$zip" "$work/$zip.sha256" --repo "$GITHUB_REPOSITORY" \
    --draft --target "$GITHUB_SHA" --title "Micropub Studio $version ($build)" \
    --notes "Mac build $build from $GITHUB_SHA." --generate-notes
