#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/release.sh

[[ $# == 1 || $# == 3 ]] || fail 'Usage: Scripts/promote-release.sh <tag> [<event-commit> <event-release-id>]'
tag="$1"
version_for_tag "$tag" >/dev/null
use_origin_repo

if [[ $# == 3 ]]; then
    [[ "$2" =~ ^[0-9a-f]{40}$ && "$3" =~ ^[1-9][0-9]*$ ]] || fail "Invalid event commit or release ID."
    release=$(gh api "repos/$GH_REPO/releases/$3")
    jq -e --argjson id "$3" '.id == $id' <<<"$release" >/dev/null ||
        fail "The live release ID does not match the event."
else
    release=$(gh api "repos/$GH_REPO/releases/tags/$tag")
fi

jq -e --arg tag "$tag" '.tag_name == $tag and .draft == false and (.published_at | type == "string" and length > 0)' \
    <<<"$release" >/dev/null || fail "The release ID must name the exact published release for $tag."
sha=$(remote_tag "$tag")
[[ $# == 1 || "$sha" == "$2" ]] || fail "The tag does not match the release event commit."
Scripts/draft-release.sh verify-asset "$sha" <<<"$release" >/dev/null ||
    fail "The published DMG does not match the live tag and its build record."

fetch_branches
require_on_dev "$sha"
current_sha=$(remote_tag "$tag")
[[ "$current_sha" == "$sha" ]] || fail "$tag moved during promotion."
main_sha=$(git rev-parse origin/main)
if [[ "$sha" == "$main_sha" ]]; then
    echo "$tag is already promoted at $sha."
    exit 0
fi
require_ahead_of_main "$sha" "$main_sha"
require_newer_build "$sha" "$main_sha" main

# Check the base Git advertises before it sends the update.
hooks=$(mktemp -d "${TMPDIR:-/tmp}/kinetic-promotion.XXXXXXXX")
trap 'rm -rf "$hooks"' EXIT
cat >"$hooks/pre-push" <<'HOOK'
#!/bin/bash
while read -r local_ref local_sha remote_ref remote_sha; do
    if [[ "$remote_ref" != refs/heads/main || "$remote_sha" != "$EXPECTED_MAIN" ]]; then
        echo "origin/main changed during promotion. Rerun promotion for this release." >&2
        exit 1
    fi
done
HOOK
chmod +x "$hooks/pre-push"
EXPECTED_MAIN="$main_sha" git -c "core.hooksPath=$hooks" push --quiet origin "$sha:refs/heads/main"
echo "Promoted $tag to main at $sha."
