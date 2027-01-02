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

here=$(cd "$(dirname "$0")" && pwd)
archive=${1:?Expected archive}
build=${2:?Expected build number}
mode=${3:?Expected verify, draft or publish}
[[ $build =~ ^[1-9][0-9]*$ && ($mode == verify || $mode == draft || $mode == publish) ]] || fail "Invalid build or mode."
if [[ $mode == publish && ${GITHUB_EVENT_NAME:-} != status ]]; then
    fail "Only Xcode Cloud status events can publish."
fi
bash "$here/check-source.sh"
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

check_tag() {
    local refs
    refs=$(gh api "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/$tag" --jq '.[].ref')
    [[ $'\n'$refs$'\n' != *$'\n'"refs/tags/$tag"$'\n'* ]] || fail "Tag already exists for $tag."
}

newer_than() {
    local i current previous
    IFS=.- read -ra current <<< "$version-$build"
    IFS=.- read -ra previous <<< "${1#v}"
    # Xcode Cloud increments the build number across marketing versions.
    (( build > 10#${previous[3]} )) || return 1
    for i in 0 1 2; do
        if (( 10#${current[i]} != 10#${previous[i]} )); then
            (( 10#${current[i]} > 10#${previous[i]} ))
            return
        fi
    done
    return 0
}

bash "$here/check-source.sh"
api="repos/$GITHUB_REPOSITORY/releases"
releases=$(gh api --paginate "$api?per_page=100" --jq '.[] | [.tag_name,.draft,.prerelease] | @tsv')
while IFS=$'\t' read -r previous draft prerelease; do
    if [[ $previous == "$tag" ]]; then
        if [[ $mode == publish && $draft == false && $prerelease == false &&
              $(gh api "repos/$GITHUB_REPOSITORY/commits/$tag" --jq .sha) == "$GITHUB_SHA" ]]; then
            echo "$tag is already published for this commit."
            exit 0
        fi
        fail "Release already exists for $tag."
    fi
    if [[ $mode == publish && $draft == false && $prerelease == false &&
          $previous =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)-([0-9]+)$ ]]; then
        # Don't move Latest backwards on a late notification or version rollback.
        newer_than "$previous" || fail "A newer stable version already exists."
    fi
done <<< "$releases"
check_tag
gh release create "$tag" "$work/$zip" "$work/$zip.sha256" --repo "$GITHUB_REPOSITORY" \
    --draft --target "$GITHUB_SHA" --title "Micropub Studio $version ($build)" \
    --notes "Mac build $build from $GITHUB_SHA." --generate-notes
if [[ $mode == draft ]]; then exit 0; fi

# Publish only the draft created above, after GitHub confirms both uploaded digests.
staged=$(gh api --paginate "$api?per_page=100" --jq "
    .[] | select(.tag_name == \"$tag\" and .draft and (.prerelease | not)) |
    [.id, .target_commitish, (.assets | sort_by(.name) | map([.name,.state,.digest] | join(\":\")) | join(\",\"))] | @tsv")
IFS=$'\t' read -r id target assets <<< "$staged"
checksum=$(shasum -a 256 "$work/$zip.sha256")
digest=$(<"$work/$zip.sha256")
[[ $id =~ ^[0-9]+$ && $staged != *$'\n'* && $target == "$GITHUB_SHA" &&
   $assets == "$zip:uploaded:sha256:${digest%% *},$zip.sha256:uploaded:sha256:${checksum%% *}" ]] ||
    fail "Unexpected draft or uploaded asset digests. Review the draft before retrying."
check_tag
bash "$here/check-source.sh"
url=$(gh api --method PATCH "$api/$id" -F draft=false -f make_latest=true \
    --jq 'select(.draft == false and .prerelease == false) | .html_url')
[[ $url == "https://github.com/$GITHUB_REPOSITORY/releases/tag/$tag" ]] ||
    fail "GitHub did not confirm stable publication of $tag."
echo "Published $url"
