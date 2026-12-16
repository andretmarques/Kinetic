#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/release.sh

verify_asset() {
    jq -er --arg sha "$1" --arg expected_digest "${2:-}" '
        ((.body // "") | split("\n") | map(rtrimstr("\r") | select(contains("<!-- kinetic-build")))) as $markers |
        select(($markers | length) == 1) |
        ($markers[0] | capture("^<!-- kinetic-build (?<sha>[0-9a-f]{40}) (?<digest>[0-9a-f]{64}) -->$")) as $build |
        select($build.sha == $sha and ($expected_digest == "" or $build.digest == $expected_digest)) |
        select(.assets == null or (.assets | type) == "array") |
        [.assets // [] | .[] | select(.name == "Kinetic.dmg")] as $assets |
        select(($assets | length) <= 1) |
        $assets[0] |
        ("sha256:" + $build.digest) as $digest |
        select(.state == null or .state == "starter" or .state == "uploaded") |
        select(.size == null or ((.size | type) == "number" and
               (.size > 0 or (.state == "starter" and .size == 0)))) |
        select(.uploader.login == null or .uploader.login == "github-actions[bot]") |
        select(.digest == null or .digest == $digest) |
        if .state == "uploaded" and .size != null and .uploader.login != null and .digest != null then
            $build.digest
        elif $expected_digest != "" then
            "pending"
        else
            empty
        end
    '
}

preflight() {
    local tag="$1" sha="$2" tag_sha releases release mode
    releases=$(release_list) || return
    release=$(release_for_tag "$tag" <<<"$releases") || return
    tag_sha=$(remote_tag "$tag") || return
    if [[ "$release" != null ]]; then
        [[ $(jq -r '.draft' <<<"$release") == true ]] ||
            fail "$tag is published. Use promote-release.yml to reconcile it."
        [[ "$tag_sha" == "$sha" ]] && verify_asset "$sha" <<<"$release" >/dev/null ||
            fail "$tag has an incomplete or mismatched draft. Repair the draft or its tag before retrying."
        mode=reuse
    else
        [[ -z "$tag_sha" || "$tag_sha" == "$sha" ]] || fail "$tag has a tag for a different commit."
        mode=build
    fi
    require_release_order "$sha" <<<"$releases" || return
    echo "$mode"
}

candidate() {
    local version="$1" sha="$2" tag mode
    [[ "$sha" =~ ^[0-9a-f]{40}$ && "$sha" == "${GITHUB_SHA:-}" && "$sha" == "$(git rev-parse HEAD)" ]] ||
        fail "The candidate must match the dispatch SHA."
    tag=$(check_candidate "$version")
    mode=$(preflight "$tag" "$sha")
    printf 'tag=%s\nmode=%s\n' "$tag" "$mode" >>"$GITHUB_OUTPUT"
    echo "$tag at $sha: $mode"
}

upload() (
    local tag="$1" sha="$2" dmg="$3" version digest mode tag_sha notes heading title body release uploaded attempt
    version=$(version_for_tag "$tag")
    [[ "${dmg##*/}" == Kinetic.dmg && -f "$dmg" && -s "$dmg" ]] || fail "A verified Kinetic.dmg is required."
    [[ "$sha" == "$(git rev-parse HEAD)" && "$tag" == "$(check_candidate "$version")" ]] ||
        fail "Checkout does not match $tag at $sha."
    mode=$(preflight "$tag" "$sha")
    if [[ "$mode" == reuse ]]; then
        return 0
    fi
    digest=$(shasum -a 256 "$dmg" | cut -d ' ' -f1)
    tag_sha=$(remote_tag "$tag")
    if [[ -z "$tag_sha" ]]; then
        git tag -a "$tag" "$sha" -m "Kinetic $version"
        git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push --quiet origin "refs/tags/$tag" ||
            [[ $(remote_tag "$tag") == "$sha" ]] || fail "Could not push the tag $tag."
    fi
    tag_sha=$(remote_tag "$tag")
    [[ "$tag_sha" == "$sha" ]] || fail "The tag $tag does not match $sha."

    notes="ReleaseNotes/$version.md"
    heading=$(head -n 1 "$notes")
    title="Kinetic $version"
    body=$(mktemp "${TMPDIR:-/tmp}/kinetic-notes.XXXXXXXX")
    trap 'rm -f "$body"' EXIT
    if [[ "$heading" == '# '* ]]; then
        title+=" · $(sed -E 's/^# [[:space:]]*|[[:space:]]+$//g' <<<"$heading")"
        tail -n +2 "$notes" >"$body"
    else
        cat "$notes" >"$body"
    fi
    printf '\n\n<!-- kinetic-build %s %s -->\n' "$sha" "$digest" >>"$body"
    if ! gh release create "$tag" "$dmg" --draft --verify-tag --title "$title" --notes-file "$body"; then
        [[ $(preflight "$tag" "$sha") == reuse ]] || fail "Draft upload failed. Inspect $tag before retrying."
        return 0
    fi
    # The release list can lag a successful upload. Retry reads while metadata is missing.
    for attempt in 1 2 3 4; do
        release=$(release_list | release_for_tag "$tag") || return
        tag_sha=$(remote_tag "$tag") || return
        [[ "$tag_sha" == "$sha" ]] || fail "$tag changed during upload. Inspect the release and tag."
        if [[ "$release" != null ]]; then
            jq -e '.draft == true' <<<"$release" >/dev/null ||
                fail "$tag changed during upload. Inspect the release and tag."
            uploaded=$(verify_asset "$sha" "$digest" <<<"$release") ||
                fail "$tag has an incomplete or mismatched draft. Repair it before retrying."
            if [[ "$uploaded" != pending ]]; then
                return 0
            fi
        fi
        if [[ "$attempt" != 4 ]]; then
            sleep "$attempt"
        fi
    done
    fail "$tag did not expose a complete draft after $attempt reads. Inspect the draft before retrying."
)

case "${1:-}" in
    candidate)
        [[ $# == 3 ]] || fail 'Usage: draft-release.sh candidate <version> <sha>'
        use_origin_repo
        candidate "$2" "$3"
        ;;
    preflight)
        [[ $# == 3 && "$3" =~ ^[0-9a-f]{40}$ ]] || fail 'Usage: draft-release.sh preflight <tag> <sha>'
        version_for_tag "$2" >/dev/null
        use_origin_repo
        preflight "$2" "$3"
        ;;
    package)
        [[ $# == 4 ]] || fail 'Usage: draft-release.sh package <debut-bin> <version> <dmg-path>'
        [[ ! -e "$4" ]] || fail "Debut requires a fresh DMG output path."
        env -u GH_TOKEN -u GITHUB_TOKEN "$2" release "$3" --no-publish --output "$4" ||
            fail "Debut could not package and verify $4."
        [[ -f "$4" && -s "$4" ]] || fail "Debut did not write the verified DMG."
        ;;
    upload)
        [[ $# == 4 && "$3" =~ ^[0-9a-f]{40}$ ]] || fail 'Usage: draft-release.sh upload <tag> <sha> <dmg-path>'
        use_origin_repo
        upload "$2" "$3" "$4"
        ;;
    verify-asset)
        [[ $# == 2 && "$2" =~ ^[0-9a-f]{40}$ ]] || fail 'Usage: draft-release.sh verify-asset <sha>'
        verify_asset "$2"
        ;;
    *) fail 'Usage: draft-release.sh candidate | preflight | package | upload | verify-asset' ;;
esac
