#!/bin/bash
set -euo pipefail

fail() {
    echo "$*" >&2
    exit 1
}

tag_for_version() {
    local version="$1"
    [[ "$version" =~ ^((alpha|beta)-[0-9]+(\.[0-9]+)*|[0-9]+\.[0-9]+\.[0-9]+)$ ]] ||
        fail 'Usage: Scripts/release.sh <version> | --publish <tag> (e.g. alpha-2.0 or 1.2.3)'
    case "$version" in
        [0-9]*) echo "v$version" ;;
        *) echo "$version" ;;
    esac
}

use_origin_repo() {
    local url repo
    url=$(git config --get remote.origin.url)
    case "$url" in
        https://github.com/*|ssh://git@github.com/*) url=${url#*github.com/} ;;
        git@github.com:*) url=${url#git@github.com:} ;;
        *) fail "origin must point to a GitHub repository." ;;
    esac
    repo=${url%.git}
    [[ "$repo" =~ ^[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+$ ]] || fail "Invalid GitHub repository in origin."
    export GH_REPO="$repo"
}

version_for_tag() {
    local tag="$1" canonical
    canonical=$(tag_for_version "${tag#v}") || return
    [[ "$tag" == "$canonical" ]] || fail "Use the canonical release tag: $canonical."
    echo "${tag#v}"
}

fetch_branches() {
    git fetch --quiet --no-tags origin +refs/heads/dev:refs/remotes/origin/dev +refs/heads/main:refs/remotes/origin/main
}

require_on_dev() {
    git merge-base --is-ancestor "$1" origin/dev || fail "The candidate is not on origin/dev."
}

require_ahead_of_main() {
    [[ "$1" != "$2" ]] && git merge-base --is-ancestor "$2" "$1" ||
        fail "The candidate must be ahead of origin/main."
}

plist_value() {
    python3 -c '
import plistlib
import sys

print(plistlib.loads(sys.stdin.buffer.read())[sys.argv[1]])
' "$1"
}

require_newer_build() {
    local sha="$1" previous="$2" label="$3" plist build prior_build LC_ALL=C
    for plist in Packaging/{Kinetic,KineticAgent}-Info.plist; do
        build=$(git show "$sha:$plist" | plist_value CFBundleVersion) || return
        [[ "$build" =~ ^0*([1-9][0-9]*)$ ]] || fail "Invalid candidate build number in $plist."
        build=${BASH_REMATCH[1]}
        prior_build=$(git show "$previous:$plist" | plist_value CFBundleVersion) || return
        [[ "$prior_build" =~ ^0*([1-9][0-9]*)$ ]] || fail "Invalid build number on $label in $plist."
        prior_build=${BASH_REMATCH[1]}
        if [[ ${#build} -lt ${#prior_build} || ( ${#build} -eq ${#prior_build} && ! "$build" > "$prior_build" ) ]]; then
            fail "The build number in $plist must be greater than on $label."
        fi
    done
}

remote_tag() {
    git ls-remote --tags origin "refs/tags/$1" "refs/tags/$1^{}" |
        awk '/\^\{\}$/ { peeled = $1; next } { tag = $1 } END { print (peeled ? peeled : tag) }'
}

release_list() {
    gh api --paginate --slurp "repos/$GH_REPO/releases?per_page=100" | jq -ce 'add // []'
}

release_for_tag() {
    jq -c --arg tag "$1" 'map(select(.tag_name == $tag)) |
        if length > 1 then error("Multiple releases for " + $tag) else first // null end'
}

check_candidate() {
    local version="$1" tag plist build app_build=''
    tag=$(tag_for_version "$version") || return
    for plist in Packaging/{Kinetic,KineticAgent}-Info.plist; do
        [[ $(plist_value CFBundleShortVersionString <"$plist") == "$version" ]] ||
            fail "$plist must have version $version."
        build=$(plist_value CFBundleVersion <"$plist") || return
        [[ "$build" =~ ^[0-9]*[1-9][0-9]*$ && ( -z "$app_build" || "$build" == "$app_build" ) ]] ||
            fail "Both plists must have the same positive build number."
        app_build="$build"
    done
    grep -q '[^[:space:]]' "ReleaseNotes/$version.md" || fail "Write ReleaseNotes/$version.md first."
    if grep -Fq '<!-- kinetic-build' "ReleaseNotes/$version.md"; then
        fail "ReleaseNotes/$version.md contains a reserved build marker."
    fi
    echo "$tag"
}

require_release_order() {
    local sha="$1" main_sha managed prior prior_tag prior_sha
    managed=$(jq -c '.[] | select(.draft == false and ((.body // "") | contains("<!-- kinetic-build")))') || return
    fetch_branches || return
    main_sha=$(git rev-parse origin/main) || return
    require_on_dev "$sha"
    require_ahead_of_main "$sha" "$main_sha"
    require_newer_build "$sha" "$main_sha" main || return

    while IFS= read -r prior; do
        [[ -n "$prior" ]] || continue
        prior_tag=$(jq -er '.tag_name' <<<"$prior") || return
        version_for_tag "$prior_tag" >/dev/null || return
        prior_sha=$(remote_tag "$prior_tag") || return
        Scripts/draft-release.sh verify-asset "$prior_sha" <<<"$prior" >/dev/null ||
            fail "Published release $prior_tag has mismatched build provenance."
        git merge-base --is-ancestor "$prior_sha" "$sha" ||
            fail "Published release $prior_tag is newer or divergent."
        require_newer_build "$sha" "$prior_sha" "$prior_tag" || return
    done <<<"$managed"
}

published_ids() {
    jq -ce 'map(select(.draft == false) | [.id, .tag_name]) | unique'
}

publish() {
    local tag="$1" user releases release id sha current_sha published current
    version_for_tag "$tag" >/dev/null
    use_origin_repo
    user=$(gh api user)
    jq -e '.type == "User" and (.login | length > 0)' <<<"$user" >/dev/null ||
        fail "Authenticate as a GitHub user to publish."
    releases=$(release_list)
    release=$(release_for_tag "$tag" <<<"$releases")
    id=$(jq -er 'select(.draft == true) | .id | select(type == "number" and . > 0 and floor == .)' <<<"$release") ||
        fail "No unpublished draft for $tag."
    sha=$(remote_tag "$tag")
    Scripts/draft-release.sh verify-asset "$sha" <<<"$release" >/dev/null ||
        fail "The draft DMG does not match the live tag and its build record."
    require_release_order "$sha" <<<"$releases"

    release=$(gh api "repos/$GH_REPO/releases/$id")
    jq -e --arg tag "$tag" --argjson id "$id" '.id == $id and .tag_name == $tag and .draft == true' \
        <<<"$release" >/dev/null || fail "Draft $tag changed before publication."
    current_sha=$(remote_tag "$tag")
    [[ "$current_sha" == "$sha" ]] && Scripts/draft-release.sh verify-asset "$sha" <<<"$release" >/dev/null ||
        fail "The draft DMG or tag changed before publication."
    published=$(published_ids <<<"$releases")
    current=$(release_list | published_ids) || fail "Could not recheck published releases."
    [[ "$current" == "$published" ]] || fail "Published releases changed. Check release order and try again."
    gh api --method PATCH "repos/$GH_REPO/releases/$id" -F draft=false >/dev/null
    echo "Published $tag. Follow main promotion with: gh run list --workflow promote-release.yml"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    cd "$(dirname "$0")/.."
    if [[ "${1:-}" == --publish ]]; then
        [[ $# == 2 ]] || fail 'Usage: Scripts/release.sh --publish <tag>'
        publish "$2"
        exit
    fi
    if [[ "${1:-}" == --check ]]; then
        [[ $# == 2 ]] || fail 'Usage: Scripts/release.sh --check <version>'
        check_candidate "$2"
        exit
    fi

    [[ $# == 1 ]] || fail 'Usage: Scripts/release.sh <version>'
    tag_for_version "$1" >/dev/null
    [[ $(git branch --show-current) == dev ]] || fail "Dispatch releases from dev."
    [[ -z $(git status --porcelain) ]] || fail "Use a clean checkout."
    git fetch --quiet --no-tags origin +refs/heads/dev:refs/remotes/origin/dev
    commit=$(git rev-parse HEAD)
    [[ "$commit" == "$(git rev-parse origin/dev)" ]] || fail "dev must be in sync with origin/dev."
    tag=$(check_candidate "$1")
    git cat-file -e "HEAD:ReleaseNotes/$1.md" || fail "Commit ReleaseNotes/$1.md to dev first."
    use_origin_repo
    gh workflow run release.yml --ref dev -f "version=$1" -f "commit=$commit"
    echo "Dispatched $tag at $commit. Find the draft run with: gh run list --workflow release.yml --branch dev"
fi
