#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

fail() {
    echo "fail: $*" >&2
    exit 1
}

reject() {
    local expected="$1"
    shift
    if "$@" >"$fixture/output" 2>&1; then
        fail "expected failure: $*"
    fi
    grep -Fq -- "$expected" "$fixture/output" || {
        cat "$fixture/output" >&2
        fail "expected error: $expected"
    }
}

setup() {
    fixture=$(mktemp -d "${TMPDIR:-/tmp}/kinetic-release.XXXXXXXX")
    trap 'rm -rf "$fixture"' EXIT
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
    export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
    export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
    export FIXTURE="$fixture"
    mkdir "$fixture/bin"
    cat > "$fixture/bin/gh" <<'SHIM'
#!/bin/bash
set -euo pipefail
[[ "$GH_REPO" == fixture/Kinetic ]] || exit 1
printf '%s\n' "$*" >>"$FIXTURE/gh.log"
case "$*" in
    'workflow run release.yml --ref dev -f version='*) ;;
    'api --paginate --slurp repos/fixture/Kinetic/releases?per_page=100')
        [[ ! -e "$FIXTURE/api-error" ]] || { echo "API unavailable" >&2; exit 1; }
        if [[ ! -e "$FIXTURE/draft-created" ]]; then
            cat "$FIXTURE/releases.json"
        elif [[ -e "$FIXTURE/after-create-once.jq" ]]; then
            jq -f "$FIXTURE/after-create-once.jq" "$FIXTURE/releases.json"
            rm "$FIXTURE/after-create-once.jq"
        elif [[ -e "$FIXTURE/after-create-error" ]]; then
            echo "API unavailable after creation" >&2
            exit 1
        elif [[ -e "$FIXTURE/after-create.jq" ]]; then
            jq -f "$FIXTURE/after-create.jq" "$FIXTURE/releases.json"
        else
            cat "$FIXTURE/releases.json"
        fi
        ;;
    'api user') cat "$FIXTURE/user.json" ;;
    'api repos/fixture/Kinetic/releases/tags/'*)
        tag=${2##*/}
        jq -ce --arg tag "$tag" 'add[] | select(.tag_name == $tag and .draft == false)' "$FIXTURE/releases.json"
        ;;
    'api repos/fixture/Kinetic/releases/'*)
        id=${2##*/}
        if [[ -e "$FIXTURE/fail-next-list" ]]; then
            mv "$FIXTURE/fail-next-list" "$FIXTURE/api-error"
        elif [[ -f "$FIXTURE/during-read.json" ]]; then
            mv "$FIXTURE/during-read.json" "$FIXTURE/releases.json"
        fi
        jq -ce --argjson id "$id" 'add[] | select(.id == $id)' "$FIXTURE/releases.json"
        ;;
    'api --method PATCH repos/fixture/Kinetic/releases/'*' -F draft=false')
        id=${4##*/}
        jq --argjson id "$id" 'map(map(if .id == $id then .draft = false else . end))' \
            "$FIXTURE/releases.json" >"$FIXTURE/patched.json"
        mv "$FIXTURE/patched.json" "$FIXTURE/releases.json"
        ;;
    'release create '*)
        [[ "$*" == *' --draft '* && "$*" == *' --verify-tag '* ]] || exit 1
        tag="$3" dmg="$4"
        shift 4
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --title) title="$2"; shift ;;
                --notes-file) notes="$2"; shift ;;
            esac
            shift
        done
        [[ ${dmg##*/} == Kinetic.dmg ]] || exit 1
        [[ -n $(git ls-remote --tags origin "refs/tags/$tag") ]] || exit 1
        digest=$(shasum -a 256 "$dmg" | cut -d ' ' -f1)
        jq -n --arg tag "$tag" --arg title "$title" --rawfile body "$notes" --arg digest "$digest" '
            [[{id: 42, tag_name: $tag, name: $title, draft: true, body: $body,
               assets: [{name: "Kinetic.dmg", state: "uploaded", size: 12,
                         digest: ("sha256:" + $digest), uploader: {login: "github-actions[bot]"}}]}]]
        ' >"$FIXTURE/releases.json"
        touch "$FIXTURE/draft-created"
        ;;
    *) echo "unexpected gh arguments: $*" >&2; exit 1 ;;
esac
SHIM
    chmod +x "$fixture/bin/gh"
    export PATH="$fixture/bin:$PATH"
    : >"$fixture/gh.log"
    echo '[[]]' >"$fixture/releases.json"
    echo '{"login":"fixture","type":"User"}' >"$fixture/user.json"

    git init -q --bare --initial-branch=main "$fixture/origin.git"
    git init -q --initial-branch=main "$fixture/work"
    cd "$fixture/work"
    mkdir Scripts Packaging ReleaseNotes
    cp "$root"/Scripts/*release.sh Scripts/
    cp "$root"/Packaging/{Kinetic,KineticAgent}-Info.plist Packaging/
    version alpha-1.0 6
    git add .
    git commit -qm main
    git config url."$fixture/origin.git".insteadOf https://github.com/fixture/Kinetic.git
    git remote add origin https://github.com/fixture/Kinetic.git
    git push -qu origin main
    main=$(git rev-parse HEAD)
    git switch -qc dev
    version alpha-2.0 7
    git add .
    git commit -qm candidate
    git push -qu origin dev
    candidate=$(git rev-parse HEAD)
}

version() {
    local plist
    for plist in Packaging/{Kinetic,KineticAgent}-Info.plist; do
        /usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $1" "$plist"
        /usr/libexec/PlistBuddy -c "Set CFBundleVersion $2" "$plist"
    done
    printf '# Around the Bend\n\nThe release body.\n' >"ReleaseNotes/$1.md"
}

dispatch() (
    setup
    Scripts/release.sh alpha-2.0 || fail "a clean synced dev candidate must dispatch"
    [[ $(cat "$fixture/gh.log") == "workflow run release.yml --ref dev -f version=alpha-2.0 -f commit=$candidate" ]] ||
        fail "expected one exact SHA and version dispatch"
    [[ $(git ls-remote --heads origin refs/heads/main | cut -f1) == "$main" &&
       $(git ls-remote --heads origin refs/heads/dev | cut -f1) == "$candidate" &&
       -z $(git ls-remote --tags origin) && -z $(git status --porcelain) ]] || fail "dispatch changed refs or files"

    : >"$fixture/gh.log"
    git switch -q --detach
    [[ $(Scripts/release.sh --check alpha-2.0) == alpha-2.0 ]] || fail "detached alpha candidate"
    reject 'from dev' Scripts/release.sh alpha-2.0
    git switch -q dev
    version beta-3 7
    [[ $(Scripts/release.sh --check beta-3) == beta-3 ]] || fail "beta tag spelling"
    version 2.3.4 7
    [[ $(Scripts/release.sh --check 2.3.4) == v2.3.4 ]] || fail "numeric tag spelling"
    git reset -q --hard HEAD
    rm ReleaseNotes/{beta-3,2.3.4}.md

    reject 'Usage:' Scripts/release.sh '../../alpha-2.0'
    reject 'version' Scripts/release.sh --check alpha-9
    /usr/libexec/PlistBuddy -c 'Set CFBundleVersion 8' Packaging/KineticAgent-Info.plist
    reject 'build number' Scripts/release.sh --check alpha-2.0
    version alpha-2.0 0
    reject 'build number' Scripts/release.sh --check alpha-2.0
    version alpha-2.0 7
    : >ReleaseNotes/alpha-2.0.md
    reject 'ReleaseNotes/alpha-2.0.md' Scripts/release.sh --check alpha-2.0
    rm ReleaseNotes/alpha-2.0.md
    reject 'ReleaseNotes/alpha-2.0.md' Scripts/release.sh --check alpha-2.0
    reject 'clean' Scripts/release.sh alpha-2.0
    git restore ReleaseNotes/alpha-2.0.md
    git commit -qm newer --allow-empty
    reject 'in sync' Scripts/release.sh alpha-2.0
    git push -q origin dev
    git reset -q --hard "$candidate"
    reject 'in sync' Scripts/release.sh alpha-2.0
    [[ ! -s "$fixture/gh.log" ]] || fail "invalid candidate called GitHub"
    echo "pass: release workflow dispatch"
)

upload_step() (
    awk '
        /^      - / { guarded = run = 0 }
        /^        id: package$/ { package = 1 }
        /^        if: steps[.]package[.]outcome == \047success\047$/ { guarded = package }
        /^        run: [|]$/ { run = guarded; next }
        /^        [^ ]/ { run = 0 }
        /^          Scripts\/draft-release[.]sh upload / {
            if (!run) invalid = 1
            found = 1
        }
        run && /^          / { sub(/^          /, ""); print }
        END { if (!found || invalid) exit 1 }
    ' "$1" || fail "upload must require successful packaging"
)

draft() (
    setup
    local tag=alpha-2.0 dmg="$fixture/Kinetic.dmg"
    cat > "$fixture/bin/debut" <<'SHIM'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >>"$FIXTURE/debut.log"
[[ "$1" == release && "$2" == alpha-2.0 && "$3" == --no-publish && "$4" == --output ]] || exit 1
[[ -z ${GH_TOKEN+x} && -z ${GITHUB_TOKEN+x} && ! -e "$FIXTURE/signing-error" ]] || exit 1
echo 'verified DMG' >"$5"
SHIM
    chmod +x "$fixture/bin/debut"

    local workflow="$root/.github/workflows/release.yml"
    [[ -f "$workflow" ]] || fail "draft workflow must pin the candidate before packaging"
    grep -Fq 'run: Scripts/draft-release.sh candidate "$VERSION" "$COMMIT"' "$workflow" ||
        fail "missing candidate validation step"
    export GITHUB_SHA=$candidate GITHUB_OUTPUT="$fixture/dispatch-output"
    GITHUB_SHA=$main reject 'dispatch SHA' Scripts/draft-release.sh candidate "$tag" "$candidate"
    GITHUB_SHA=$main reject 'dispatch SHA' Scripts/draft-release.sh candidate "$tag" "$main"
    Scripts/draft-release.sh candidate "$tag" "$candidate"
    grep -Fxq 'mode=build' "$GITHUB_OUTPUT" || fail "workflow did not request build"
    upload_step "$workflow" >"$fixture/upload"
    sed '/^          Scripts\/draft-release.sh upload /d' "$workflow" >"$fixture/no-upload.yml"
    reject 'upload must require successful packaging' upload_step "$fixture/no-upload.yml"
    sed '/^        if: steps.package.outcome/d' "$workflow" >"$fixture/no-guard.yml"
    reject 'upload must require successful packaging' upload_step "$fixture/no-guard.yml"

    local mode
    mode=$(Scripts/draft-release.sh preflight "$tag" "$candidate") || fail "a new candidate must reach packaging"
    [[ "$mode" == build ]] || fail "new candidate did not request build"
    touch "$fixture/signing-error"
    reject 'Debut' Scripts/draft-release.sh package "$fixture/bin/debut" "$tag" "$dmg"
    [[ -z $(git ls-remote --tags origin) && ! -e "$dmg" ]] ||
        fail "failed signing wrote a tag or DMG"
    [[ $(cat "$fixture/releases.json") == '[[]]' ]] || fail "failed signing created a draft"
    reject 'verified Kinetic.dmg' Scripts/draft-release.sh upload "$tag" "$candidate" "$dmg"

    git tag "$tag" "$main"
    git push -q origin "refs/tags/$tag"
    reject 'tag' Scripts/draft-release.sh preflight "$tag" "$candidate"
    git push -q origin ":refs/tags/$tag"
    git tag -d "$tag" >/dev/null

    rm "$fixture/signing-error"
    GH_TOKEN=github GITHUB_TOKEN=github Scripts/draft-release.sh package "$fixture/bin/debut" "$tag" "$dmg"
    echo '[[]]' >"$fixture/after-create-once.jq"
    TAG=$tag COMMIT=$candidate RUNNER_TEMP=$fixture bash -eo pipefail "$fixture/upload" ||
        fail "upload must verify the draft after it becomes visible"
    [[ $(grep -c '^release create ' "$fixture/gh.log") -eq 1 ]] || fail "upload retried release creation"
    [[ $(sed -n '/^release create /,$p' "$fixture/gh.log" | grep -c '^api --paginate ') -eq 2 ]] ||
        fail "upload must read again after the first read hides the draft"
    [[ $(git cat-file -t "refs/tags/$tag") == tag ]] || fail "release tag must be annotated"
    [[ $(git ls-remote origin "refs/tags/$tag^{}" | cut -f1) == "$candidate" ]] ||
        fail "tag must point to the verified commit"
    jq -e --arg sha "$candidate" --arg digest "$(shasum -a 256 "$dmg" | cut -d ' ' -f1)" '
        .[0][0] | .draft and .name == "Kinetic alpha-2.0 · Around the Bend" and
        (.body | contains("The release body.") and (contains("# Around the Bend") | not) and
         ([split("\n")[] | select(startswith("<!-- kinetic-build"))] == ["<!-- kinetic-build " + $sha + " " + $digest + " -->"]))
    ' "$fixture/releases.json" >/dev/null || fail "draft title, notes or provenance is wrong"
    [[ $(git ls-remote --heads origin refs/heads/main | cut -f1) == "$main" ]] ||
        fail "draft moved main"

    touch "$fixture/signing-error"
    mode=$(Scripts/draft-release.sh preflight "$tag" "$candidate")
    if [[ "$mode" == build ]]; then
        Scripts/draft-release.sh package "$fixture/bin/debut" "$tag" "$fixture/retry/Kinetic.dmg"
    fi
    [[ "$mode" == reuse && $(wc -l <"$fixture/debut.log") -eq 2 ]] || fail "draft retry signed again"
    Scripts/draft-release.sh upload "$tag" "$candidate" "$dmg"
    [[ $(grep -c '^release create ' "$fixture/gh.log") -eq 1 ]] || fail "draft retry uploaded again"

    git commit -qm newer --allow-empty
    git push -q origin dev
    git switch -q --detach "$candidate"
    : >"$GITHUB_OUTPUT"
    Scripts/draft-release.sh candidate "$tag" "$candidate"
    grep -Fxq 'mode=reuse' "$GITHUB_OUTPUT" || fail "original run must reuse its draft after dev advances"

    cp "$fixture/releases.json" "$fixture/complete.json"
    local newer
    newer=$(git rev-parse origin/dev)
    git tag alpha-2.1 "$newer"
    git push -q origin refs/tags/alpha-2.1
    release_json alpha-2.1 "$newer" 43 false >"$fixture/newer.json"
    jq -s '.[0] + [[.[1]]]' "$fixture/complete.json" "$fixture/newer.json" >"$fixture/releases.json"
    reject 'newer or divergent' Scripts/draft-release.sh preflight "$tag" "$candidate"
    [[ $(remote_main) == "$main" ]] || fail "fixture requires the newer release to be pending promotion"

    jq '.[0][0].assets[0].digest = "sha256:wrong"' "$fixture/complete.json" >"$fixture/releases.json"
    reject 'Repair' Scripts/draft-release.sh preflight "$tag" "$candidate"
    jq '.[0][0].assets = []' "$fixture/complete.json" >"$fixture/releases.json"
    reject 'Repair' Scripts/draft-release.sh preflight "$tag" "$candidate"
    echo '[[]]' >"$fixture/releases.json"
    [[ $(Scripts/draft-release.sh preflight "$tag" "$candidate") == build ]] ||
        fail "deleting only the incomplete draft must allow a retry"
    Scripts/draft-release.sh upload "$tag" "$candidate" "$dmg"
    [[ $(Scripts/draft-release.sh preflight "$tag" "$candidate") == reuse &&
       $(git ls-remote origin "refs/tags/$tag^{}" | cut -f1) == "$candidate" ]] ||
        fail "the retry must recreate the draft and preserve its tag"

    jq '.[0][0].draft = false' "$fixture/complete.json" >"$fixture/releases.json"
    reject 'reconcile' Scripts/draft-release.sh preflight "$tag" "$candidate"
    touch "$fixture/api-error"
    reject 'API unavailable' Scripts/draft-release.sh preflight "$tag" "$candidate"

    rm "$fixture/api-error"
    echo '[[]]' >"$fixture/releases.json"
    git switch -q dev
    version alpha-2.2 6
    git add Packaging ReleaseNotes
    git commit -qm 'candidate equals main build'
    git push -q origin dev
    local stale_build
    stale_build=$(git rev-parse HEAD)
    GITHUB_SHA=$stale_build reject 'greater than on main' Scripts/draft-release.sh candidate alpha-2.2 "$stale_build"

    version 2.0 7
    git add Packaging ReleaseNotes
    git commit -qm 'invalid two-part version'
    git push -q origin dev
    GITHUB_SHA=$(git rev-parse HEAD)
    : >"$GITHUB_OUTPUT"
    : >"$fixture/gh.log"
    reject 'Usage:' Scripts/draft-release.sh candidate 2.0 "$GITHUB_SHA"
    [[ ! -s "$GITHUB_OUTPUT" && ! -s "$fixture/gh.log" ]] ||
        fail "invalid version wrote workflow outputs or called GitHub"
    draft_upload_reads
    echo "pass: release workflow draft"
)

draft_upload_reads() (
    setup
    local tag=alpha-2.0 dmg="$fixture/Kinetic.dmg" response error reads filter expected_reads
    echo 'verified DMG' >"$dmg"

    while IFS='|' read -r response error expected_reads filter; do
        rm -f "$fixture"/{draft-created,after-create-once.jq,after-create.jq,after-create-error}
        echo '[[]]' >"$fixture/releases.json"
        : >"$fixture/gh.log"
        case "$response" in
            delayed) printf '%s\n' "$filter" >"$fixture/after-create-once.jq" ;;
            fixed) printf '%s\n' "$filter" >"$fixture/after-create.jq" ;;
            error) touch "$fixture/after-create-error" ;;
        esac

        if [[ -z "$error" ]]; then
            Scripts/draft-release.sh upload "$tag" "$candidate" "$dmg" ||
                fail "upload must verify the draft after $filter recovers"
        else
            reject "$error" Scripts/draft-release.sh upload "$tag" "$candidate" "$dmg"
        fi
        reads=$(sed -n '/^release create /,$p' "$fixture/gh.log" | grep -c '^api --paginate ')
        [[ "$reads" == "$expected_reads" && $(grep -c '^release create ' "$fixture/gh.log") -eq 1 ]] ||
            fail "$response $filter must make $expected_reads verification reads and one upload"
    done <<'CASES'
delayed||2|.[0][0].assets = []
delayed||2|.[0][0].assets[0] |= (.state = "starter" | .size = 0 | .digest = null)
delayed||2|.[0][0].assets[0].digest = null
fixed|did not expose a complete draft|4|.[0][0].assets[0].digest = null
fixed|mismatched draft|1|.[0][0] |= (.body |= sub("kinetic-build [0-9a-f]{40}"; "kinetic-build 0000000000000000000000000000000000000000") | .assets = [])
fixed|mismatched draft|1|.[0][0].assets[0] |= (.state = null | .digest = "sha256:wrong")
fixed|mismatched draft|1|.[0][0].assets[0] |= (.uploader.login = "wrong" | .digest = null)
fixed|mismatched draft|1|.[0][0].assets += .[0][0].assets
fixed|mismatched draft|1|.[0][0].assets[0] |= (.size = 0 | .digest = null)
fixed|changed during upload|1|.[0][0].draft = "true"
error|API unavailable after creation|1|
CASES
)

release_json() {
    local tag="$1" sha="$2" id="$3" draft="$4"
    jq -n --arg tag "$tag" --arg sha "$sha" --argjson id "$id" --argjson draft "$draft" '
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" as $digest |
        {id: $id, tag_name: $tag, draft: $draft, published_at: (if $draft then null else "2026-01-01T00:00:00Z" end),
         body: ("Release notes.\n<!-- kinetic-build " + $sha + " " + $digest + " -->"),
         assets: [{name: "Kinetic.dmg", state: "uploaded", size: 12, digest: ("sha256:" + $digest),
                   uploader: {login: "github-actions[bot]"}}]}
    '
}

publish() (
    setup
    local tag=alpha-2.0
    git tag -a "$tag" -m candidate "$candidate"
    git push -q origin "refs/tags/$tag"
    release_json "$tag" "$candidate" 42 true | jq '[ [.] ]' >"$fixture/releases.json"
    Scripts/release.sh --publish "$tag" || fail "maintainer must be able to publish the verified draft"
    [[ $(grep '^api --method PATCH ' "$fixture/gh.log") == 'api --method PATCH repos/fixture/Kinetic/releases/42 -F draft=false' ]] ||
        fail "publish must PATCH the checked release ID once"
    [[ $(git ls-remote --heads origin refs/heads/main | cut -f1) == "$main" ]] ||
        fail "publish moved main"

    : >"$fixture/gh.log"
    release_json "$tag" "$candidate" 42 true >"$fixture/candidate.json"
    jq '[ [. | .assets[0].digest = "sha256:wrong"] ]' "$fixture/candidate.json" >"$fixture/releases.json"
    reject 'DMG' Scripts/release.sh --publish "$tag"
    jq '[ [.] ]' "$fixture/candidate.json" >"$fixture/releases.json"
    git tag -f "$tag" "$main" >/dev/null
    git push -q --force origin "refs/tags/$tag"
    reject 'DMG' Scripts/release.sh --publish "$tag"
    git tag -f "$tag" "$candidate" >/dev/null
    git push -q --force origin "refs/tags/$tag"

    echo '{"login":"github-actions[bot]","type":"Bot"}' >"$fixture/user.json"
    reject 'GitHub user' Scripts/release.sh --publish "$tag"
    echo '{"login":"fixture","type":"User"}' >"$fixture/user.json"

    git commit -qm newer --allow-empty
    git push -q origin dev
    local newer
    newer=$(git rev-parse HEAD)
    git tag alpha-2.1 "$newer"
    git push -q origin refs/tags/alpha-2.1
    release_json alpha-2.1 "$newer" 43 false >"$fixture/newer.json"
    jq -s 'map([.])' "$fixture/candidate.json" "$fixture/newer.json" >"$fixture/releases.json"
    reject 'newer or divergent' Scripts/release.sh --publish "$tag"
    mv "$fixture/releases.json" "$fixture/during-read.json"
    jq '[ [.] ]' "$fixture/candidate.json" >"$fixture/releases.json"
    touch "$fixture/fail-next-list"
    reject 'Could not recheck published releases' Scripts/release.sh --publish "$tag"
    rm "$fixture/api-error"
    reject 'Published releases changed' Scripts/release.sh --publish "$tag"
    [[ $(git ls-remote --heads origin refs/heads/main | cut -f1) == "$main" ]] ||
        fail "fixture requires the newer release to be pending promotion"
    if grep -q '^api --method PATCH ' "$fixture/gh.log"; then
        fail "invalid publication sent a PATCH"
    fi
    publish_build_order
    echo "pass: release workflow publish"
)

publish_build_order() (
    setup
    local prior_tag=alpha-2.0 prior tag sha build
    version "$prior_tag" 8
    git commit -qam 'first draft at build 8'
    prior=$(git rev-parse HEAD)
    git tag "$prior_tag"
    git push -q origin dev "refs/tags/$prior_tag"
    release_json "$prior_tag" "$prior" 42 true >"$fixture/prior.json"

    for build in 7 8; do
        tag="alpha-3.$build"
        version "$tag" "$build"
        git add Packaging ReleaseNotes
        git commit -qm "second draft at build $build"
        sha=$(git rev-parse HEAD)
        git tag "$tag"
        git push -q origin dev "refs/tags/$tag"
        release_json "$tag" "$sha" 43 true >"$fixture/next-$build.json"
        jq -s 'map([.])' "$fixture/prior.json" "$fixture/next-$build.json" >"$fixture/releases.json"
        [[ $(Scripts/draft-release.sh preflight "$tag" "$sha") == reuse ]] ||
            fail "both builds exceed main before the first release is published"
    done

    for build in 7 8; do
        tag="alpha-3.$build"
        jq -s 'map([.]) | .[0][0].draft = false' "$fixture/prior.json" "$fixture/next-$build.json" >"$fixture/releases.json"
        version "$tag" 9
        sha=$(git rev-parse "$tag")
        reject "greater than on $prior_tag" Scripts/draft-release.sh preflight "$tag" "$sha"
        reject "greater than on $prior_tag" Scripts/release.sh --publish "$tag"
        [[ $(remote_main) == "$main" ]] || fail "fixture requires the first release to be pending promotion"
    done
    git push -q origin "$prior:refs/heads/main"
    reject 'greater than on main' Scripts/release.sh --publish "$tag"
    if grep -q '^api --method PATCH ' "$fixture/gh.log"; then
        fail "build regression sent a PATCH"
    fi
)

remote_main() {
    git ls-remote --heads origin refs/heads/main | cut -f1
}

promotion_step() {
    local workflow="$root/.github/workflows/promote-release.yml"
    [[ -f "$workflow" ]] || fail "promotion workflow must handle publication and dev reconciliation"
    grep -A1 '^  release:$' "$workflow" | grep -Fxq '    types: [published]' &&
        grep -Fq '  workflow_dispatch:' "$workflow" &&
        grep -Fq "if: github.event_name == 'release' || github.ref == 'refs/heads/dev'" "$workflow" &&
        grep -Fq 'ref: ${{ github.sha }}' "$workflow" &&
        grep -Fq 'contents: write' "$workflow" || fail "promotion must run pinned to the event with permission to push"
    if grep -Fq 'secrets.' "$workflow"; then
        fail "promotion must not use signing secrets"
    fi
    awk '/^        run: [|]$/ { run = 1; next }
         run && /^          / { sub(/^          /, ""); print; next }
         run { exit }' "$workflow" >"$fixture/promote"
    [[ -s "$fixture/promote" ]] || fail "missing promotion workflow step"
    bash -eo pipefail "$fixture/promote"
}

promote() (
    setup
    local tag=alpha-2.0 newer outside
    git tag -a "$tag" -m candidate "$candidate"
    git push -q origin "refs/tags/$tag"
    git commit -qm newer --allow-empty
    git push -q origin dev
    newer=$(git rev-parse HEAD)
    release_json "$tag" "$candidate" 42 false >"$fixture/candidate.json"
    release_json alpha-2.1 "$newer" 43 false >"$fixture/newer.json"
    jq -s 'map([.])' "$fixture/candidate.json" "$fixture/newer.json" >"$fixture/releases.json"
    reject 'event commit' Scripts/promote-release.sh "$tag" "$main" 42
    reject 'release ID' Scripts/promote-release.sh "$tag" "$candidate" 43

    local edit error
    while IFS='|' read -r edit error; do
        jq "[ [$edit] ]" "$fixture/candidate.json" >"$fixture/releases.json"
        reject "$error" Scripts/promote-release.sh "$tag" "$candidate" 42
        [[ $(remote_main) == "$main" ]] || fail "invalid release moved main"
    done <<'CASES'
.draft = true|published release
.published_at = null|published release
.assets = []|DMG
.assets[0].name = "Alternate.dmg"|DMG
.assets[0].digest = null|DMG
.assets[0].digest = "sha256:wrong"|DMG
.assets[0].uploader.login = "fixture"|DMG
.assets[0].state = "starter"|DMG
.assets[0].size = 0|DMG
.body += "\n<!-- kinetic-build extra -->"|DMG
CASES
    jq '[ [.] ]' "$fixture/candidate.json" >"$fixture/releases.json"

    git tag -f "$tag" "$newer" >/dev/null
    git push -q --force origin "refs/tags/$tag"
    reject 'event commit' Scripts/promote-release.sh "$tag" "$candidate" 42
    reject 'DMG' Scripts/promote-release.sh "$tag"

    git switch -qc divergent "$main"
    git commit -qm outside --allow-empty
    outside=$(git rev-parse HEAD)
    git tag -f "$tag" "$outside" >/dev/null
    git push -q --force origin "refs/tags/$tag"
    release_json "$tag" "$outside" 42 false | jq '[ [.] ]' >"$fixture/releases.json"
    reject 'not on origin/dev' Scripts/promote-release.sh "$tag" "$outside" 42
    [[ $(remote_main) == "$main" ]] || fail "unreachable release moved main"

    git tag -fa "$tag" -m candidate "$candidate" >/dev/null
    git push -q --force origin "refs/tags/$tag"
    jq '[ [.] ]' "$fixture/candidate.json" >"$fixture/releases.json"
    GITHUB_EVENT_NAME=release TAG=$tag GITHUB_SHA=$candidate RELEASE_ID=42 promotion_step
    [[ $(remote_main) == "$candidate" && $(git ls-remote origin refs/heads/dev | cut -f1) == "$newer" ]] ||
        fail "promotion must advance main to the tag and leave newer dev alone"

    # A release published directly on GitHub still has to advance the build number.
    git tag beta-3 "$newer"
    git push -q origin refs/tags/beta-3
    release_json beta-3 "$newer" 43 false | jq '[ [.] ]' >"$fixture/releases.json"
    reject 'greater than on main' Scripts/promote-release.sh beta-3 "$newer" 43
    [[ $(remote_main) == "$candidate" ]] || fail "promotion regressed the build number"
    jq '[ [.] ]' "$fixture/candidate.json" >"$fixture/releases.json"

    git push -q origin "$newer:refs/heads/main"
    reject 'ahead of origin/main' Scripts/promote-release.sh "$tag" "$candidate" 42
    [[ $(remote_main) == "$newer" ]] || fail "stale release moved main"
    git push -q --force origin "$outside:refs/heads/main"
    reject 'ahead of origin/main' Scripts/promote-release.sh "$tag" "$candidate" 42
    [[ $(remote_main) == "$outside" ]] || fail "divergent release moved main"
    if grep -Eq '^api --method|^release create ' "$fixture/gh.log"; then
        fail "promotion changed a release"
    fi
    echo "pass: release workflow promote"
)

retry() (
    setup
    local tag=alpha-2.0 newer
    git tag "$tag" "$candidate"
    git push -q origin "refs/tags/$tag"
    release_json "$tag" "$candidate" 42 false | jq '[ [.] ]' >"$fixture/releases.json"
    git commit -qm newer --allow-empty
    git push -q origin dev
    newer=$(git rev-parse HEAD)

    export REAL_GIT
    REAL_GIT=$(command -v git)
    cat > "$fixture/bin/git" <<'SHIM'
#!/bin/bash
set -euo pipefail
if [[ "$1" == push || ( "$1" == -c && "${3:-}" == push ) ]]; then
    echo "$*" >>"$FIXTURE/push.log"
    if [[ -s "$FIXTURE/competitor" ]]; then
        "$REAL_GIT" push -q origin "$(cat "$FIXTURE/competitor"):refs/heads/main"
    fi
fi
exec "$REAL_GIT" "$@"
SHIM
    chmod +x "$fixture/bin/git"
    echo "$newer" >"$fixture/competitor"
    reject 'rejected' Scripts/promote-release.sh "$tag"
    [[ $(remote_main) == "$newer" ]] || fail "promotion overwrote a competing push"

    restore_main() {
        git --git-dir="$fixture/origin.git" update-ref refs/heads/main "$main" "$(cat "$fixture/competitor")"
        rm "$fixture/competitor"
    }
    restore_main

    local higher lower
    version alpha-2.1 8
    git add Packaging ReleaseNotes
    git commit -qm 'competing build 8'
    higher=$(git rev-parse HEAD)
    version alpha-2.2 7
    git add Packaging ReleaseNotes
    git commit -qm 'descendant build 7'
    lower=$(git rev-parse HEAD)
    git tag alpha-2.2
    git push -q origin dev refs/tags/alpha-2.2
    git merge-base --is-ancestor "$higher" "$lower" || fail "build 7 must descend from build 8"
    release_json alpha-2.2 "$lower" 43 false | jq '[ [.] ]' >"$fixture/releases.json"
    [[ $(remote_main) == "$main" ]] || fail "race must start at build 6"
    echo "$higher" >"$fixture/competitor"
    reject 'origin/main changed during promotion' Scripts/promote-release.sh alpha-2.2
    [[ $(remote_main) == "$higher" ]] || fail "promotion replaced build 8 with build 7"
    reject 'greater than on main' Scripts/promote-release.sh alpha-2.2
    [[ $(remote_main) == "$higher" ]] || fail "retry regressed main"

    restore_main
    release_json "$tag" "$candidate" 42 false | jq '[ [.] ]' >"$fixture/releases.json"
    : >"$fixture/push.log"
    GITHUB_EVENT_NAME=workflow_dispatch TAG=$tag GITHUB_SHA=$newer RELEASE_ID='' promotion_step
    GITHUB_EVENT_NAME=workflow_dispatch TAG=$tag GITHUB_SHA=$newer RELEASE_ID='' promotion_step
    [[ $(remote_main) == "$candidate" && $(wc -l <"$fixture/push.log") -eq 1 ]] ||
        fail "retry must stop writing after the exact tag is promoted"
    echo "pass: release workflow retry"
)

verify_workflow() {
    local workflow="$root/.github/workflows/build.yml"
    grep -A1 '^  pull_request:$' "$workflow" | grep -Fxq '    branches: [dev]' ||
        fail "Verify must run on pull requests targeting dev"
    grep -A1 '^  push:$' "$workflow" | grep -Fxq '    branches: [dev]' ||
        fail "Verify must run after dev merges"
    grep -Fq '  workflow_dispatch:' "$workflow" &&
        grep -Fq '  contents: read' "$workflow" && grep -Fq '    name: Verify' "$workflow" &&
        grep -Fq '    runs-on: macos-26' "$workflow" &&
        grep -Fq 'persist-credentials: false' "$workflow" &&
        grep -Fq 'run: bash Scripts/release-workflow.test.sh all' "$workflow" &&
        grep -Eq '^ +(- )?run: python3 Scripts/check-links[.]py$' "$workflow" &&
        grep -Fq 'run: swift test' "$workflow" && grep -Fq 'run: ./build.sh release' "$workflow" ||
        fail "Verify is missing a check or read-only checkout"
    if grep -Eq 'secrets[.]|^[[:space:]]+tags:|contents: write|pull_request_target' "$workflow"; then
        fail "Verify grants release access"
    fi
    echo "pass: release workflow verify"
}

docs() {
    local guide="$root/CLAUDE.md" readme="$root/README.md"
    if grep -Eq 'newest git tag|pushes `main` and a tag|releases are made from main' "$guide" "$readme"; then
        fail "docs still describe releasing from main or treating a tag as published"
    fi
    grep -Fq 'Scripts/release.sh <version>' "$guide" &&
        grep -Fq 'gh run rerun <draft-run-id>' "$guide" &&
        grep -Fq 'Scripts/release.sh --publish <tag>' "$guide" &&
        grep -Fq 'gh workflow run promote-release.yml --ref dev -f tag=<tag>' "$guide" &&
        grep -Fq 'https://github.com/andretmarques/Kinetic/releases' "$guide" &&
        grep -Fq 'CLAUDE.md#release' "$readme" &&
        [[ $(grep -Fc 'https://github.com/andretmarques/Kinetic/releases/latest/download/Kinetic.dmg' "$readme") == 2 ]] ||
        fail "missing draft, publish or reconciliation instructions or published download links"
    grep -Fq 'gh release delete <tag>' "$guide" &&
        grep -Fq 'keeps the existing tag' "$guide" &&
        grep -Fq 'recorded SHA' "$guide" ||
        fail "missing recovery instructions for deleting only the draft and rerunning its pinned workflow"
    echo "pass: release workflow docs"
}

case "${1:-all}" in
    dispatch) dispatch ;;
    draft) draft ;;
    publish) publish ;;
    promote) promote ;;
    retry) retry ;;
    verify) verify_workflow ;;
    docs) docs ;;
    all) verify_workflow; dispatch; draft; publish; promote; retry; docs ;;
    *) fail "unknown fixture: $1" ;;
esac
