#!/usr/bin/env bash
# Tests for the skillspector-included sensor set. Needs bash, git and jq.
#
# ynd and docker are stubs that log what they were asked, so these run without a
# network or a Docker daemon and can tell what was scanned. LIVE=1 adds a run of the
# real ynd and the pinned scanner image on a small harness; it needs both and the network.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
set_dir="$(dirname "$here")"
script="$set_dir/included-skills.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# --- stubs -----------------------------------------------------------------

bin="$work/bin"
mkdir -p "$bin"
cat >"$bin/ynd" <<'EOF'
#!/usr/bin/env bash
# Stub: compose prints $STUB_COMPOSE; preview writes $STUB_SKILLS, $STUB_AGENTS and
# $STUB_FILES (further files under .claude/skills, as ynd merges an included skill's
# files into a local skill of the same name).
echo "ynd $*" >>"$STUB_LOG"
case "$1" in
  compose) cat "$STUB_COMPOSE" ;;
  preview)
    out=""
    hdir="$2"
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == -o ]]; then out="$2"; fi
      shift
    done
    mkdir -p "$out/.claude/skills" "$out/.claude/agents"
    for s in $STUB_SKILLS; do
      mkdir -p "$out/.claude/skills/$s"
      printf -- '---\nname: %s\ndescription: stub\n---\n# %s\n' "$s" "$s" >"$out/.claude/skills/$s/SKILL.md"
      # a preview of one include (solo) is built from its ref, so say which: the content
      # then shows which commit a staged skill came from
      case "$hdir" in *solo-*) echo "# built-from: $(jq -r '[.includes[]?.ref] | join(",")' "$hdir/.agents/harness/plugin.json")" >>"$out/.claude/skills/$s/SKILL.md" ;; esac
    done
    for a in ${STUB_AGENTS:-}; do echo "# $a" >"$out/.claude/agents/$a.md"; done
    for f in ${STUB_FILES:-}; do mkdir -p "$out/.claude/skills/$(dirname "$f")"; echo "# $f" >"$out/.claude/skills/$f"; done
    ;;
  *) exit 64 ;;
esac
EOF
cat >"$bin/docker" <<'EOF'
#!/usr/bin/env bash
# Stub: logs the call and every file in the tree it was asked to scan.
echo "docker $*" >>"$STUB_LOG"
stage=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --volume) case "$2" in *:/scan:ro) stage="${2%:/scan:ro}" ;; esac ;;
  esac
  shift
done
if [[ -n "$stage" ]]; then
  (cd "$stage" && find . -type f | sed 's|^\./||' | sort | sed 's|^|stage: |') >>"$STUB_LOG"
  (cd "$stage" && grep -r '^# built-from: ' . | sed 's|^\./|content: |') >>"$STUB_LOG" || true
fi
echo "stub scanner: ${STUB_DOCKER_MSG:-0 active finding(s)}"
exit "${STUB_DOCKER_EXIT:-0}"
EOF
chmod +x "$bin/ynd" "$bin/docker"
export STUB_LOG="$work/stub.log"
export STUB_COMPOSE="$work/compose.json"
export STUB_SKILLS="alpha beta gamma dup mine"

# --- fixtures --------------------------------------------------------------

A_URL="https://github.com/acme/skills-a"
B_URL="https://github.com/acme/skills-b"
SHA1="a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2"
SHA2="b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3"
SHA3="c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4"
SENSOR_URL="https://github.com/eyelock/actions"

git_q() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }

# manifest <includes json>: a harness manifest with those includes.
manifest() { jq -n --argjson i "$1" '{name: "h", version: "0.1.0", includes: $i}'; }

# ledger <url sha>...: a ledger in the shape the Wheelhouse keeps.
ledger() {
  echo "# Pinned includes"
  while [[ $# -gt 1 ]]; do
    # shellcheck disable=SC2016 # the backticks are Markdown
    printf '\n## %s\n\n- **Source:** `%s` at `%s`\n- **Why:** a test.\n' "$1" "$1" "$2"
    shift 2
  done
}

# repo <dir>: an empty repository with one in-repo skill.
repo() {
  rm -rf "$1" && mkdir -p "$1" && git -C "$1" init -q -b main
  mkdir -p "$1/.agents/harness" "$1/skills/mine"
  printf -- '---\nname: mine\ndescription: stub\n---\n# mine\n' >"$1/skills/mine/SKILL.md"
}

commit_all() { git -C "$1" add -A && git_q -C "$1" commit -q -m "$2"; }

# compose_json <skill:source>...: what ynd compose reports.
compose_json() {
  local arg items=()
  for arg in "$@"; do items+=("{\"name\":\"${arg%%:*}\",\"source\":\"${arg#*:}\"}"); done
  local list
  list="$(IFS=,; echo "${items[*]:-}")"
  echo "{\"artifacts\":{\"skills\":[$list],\"agents\":[],\"rules\":[],\"commands\":[]}}" >"$STUB_COMPOSE"
}

# sensor <dir> [args]: run the script in a tree, with stubs first on the PATH.
sensor() {
  local dir="$1"
  shift
  : >"$STUB_LOG"
  RC=0
  OUT="$(cd "$dir" && PATH="$bin:$PATH" bash "$script" "$@" 2>"$work/stderr")" || RC=$?
  ERR="$(cat "$work/stderr")"
}

expect_rc() { [[ "$RC" == "$1" ]] || { echo "$OUT" >&2; echo "$ERR" >&2; fail "$2: exit $RC, wanted $1"; }; }
expect_out() { grep -qE -- "$1" <<<"$OUT" || { echo "$OUT" >&2; fail "$2: output lacks /$1/"; }; }
expect_log() { grep -qE -- "$1" "$STUB_LOG" || { cat "$STUB_LOG" >&2; fail "$2: stub log lacks /$1/"; }; }
expect_no_log() { ! grep -qE -- "$1" "$STUB_LOG" || { cat "$STUB_LOG" >&2; fail "$2: stub log has /$1/"; }; }

# --- the sensor set itself ---------------------------------------------------

bash "$script" --help >/dev/null || fail "--help"
manifest_json="$set_dir/.agents/harness/plugin.json"
jq -e '.sensors["skillspector-included"]
       | .category == "behaviour" and .tolerance == "blocking" and (has("ratchet") | not)
         and .source.command == "\"$YNH_HARNESS_DIR/included-skills.sh\""' "$manifest_json" >/dev/null \
  || fail "the sensor is not a blocking behaviour command sensor without a ratchet"
# shellcheck disable=SC2016 # matching the script text, not expanding it
pinned="$(grep -o 'SCANNER_IMAGE="${INCLUDED_SKILLS_IMAGE:-[^}]*}' "$script" | sed 's/.*:-//; s/}$//')"
[[ "$pinned" =~ ^ghcr\.io/eyelock/skillspector:[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "the scanner image is not an exact version: $pinned"
jq -e --arg c "docker run --rm $pinned --version" '.sensors["skillspector-included"].version_command == $c' "$manifest_json" >/dev/null \
  || fail "version_command does not name the scanner image the script runs ($pinned)"
echo "ok: a blocking behaviour command sensor, version_command names the pinned scanner"

# --- the sensor set is released like an action ------------------------------

# It is a workspace package whose version is the release's version; plugin.json repeats it.
repo_root="$(dirname "$set_dir")"
command -v node >/dev/null 2>&1 || fail "node is needed to test the release plan"
pkg_version="$(jq -r .version "$set_dir/package.json")"
[[ "$(jq -r .name "$set_dir/package.json")" == "$(basename "$set_dir")" ]] || fail "package.json is not named for its directory"
[[ "$(jq -r .version "$manifest_json")" == "$pkg_version" ]] \
  || fail "plugin.json version $(jq -r .version "$manifest_json") is not the package version $pkg_version (scripts/sync-plugin-version.mjs copies one to the other)"
grep -qE '^\s*-\s*"?skillspector-included"?\s*$' "$repo_root/pnpm-workspace.yaml" || fail "skillspector-included is not a workspace package"
# a copy of the release tooling and the package, in a repository with no tags: the plan lists it
# as skillspector-included-v<version> with a moving -v<major>, and no image; once tagged it is not listed again.
rp="$work/release-plan"
mkdir -p "$rp/scripts" "$rp/skillspector-included/.agents/harness"
cp "$repo_root/scripts/release-plan.mjs" "$repo_root/scripts/sync-plugin-version.mjs" "$rp/scripts/"
cp "$repo_root/pnpm-workspace.yaml" "$rp/"
cp "$set_dir/package.json" "$rp/skillspector-included/"
cp "$manifest_json" "$rp/skillspector-included/.agents/harness/"
git -C "$rp" init -q -b main && commit_all "$rp" init
plan="$(node "$rp/scripts/release-plan.mjs" 2>/dev/null)"
jq -e --arg v "$pkg_version" '.releases | map(select(.action == "skillspector-included"))
       | length == 1 and .[0].version == $v and .[0].tag == "skillspector-included-v\($v)"
         and .[0].majorTag == "skillspector-included-v\($v | split(".")[0])" and .[0].image == false' <<<"$plan" >/dev/null \
  || fail "the release plan does not list skillspector-included as a tagged release without an image: $plan"
git -C "$rp" tag "skillspector-included-v$pkg_version"
plan="$(node "$rp/scripts/release-plan.mjs" 2>/dev/null)"
jq -e '.releases | map(select(.action == "skillspector-included")) | length == 0' <<<"$plan" >/dev/null \
  || fail "a tagged skillspector-included is listed again: $plan"
# after a changeset bumps package.json, plugin.json follows
jq '.version = "1.2.0"' "$rp/skillspector-included/package.json" >"$rp/p.json" && mv "$rp/p.json" "$rp/skillspector-included/package.json"
node "$rp/scripts/sync-plugin-version.mjs" 2>/dev/null
[[ "$(jq -r .version "$rp/skillspector-included/.agents/harness/plugin.json")" == 1.2.0 ]] || fail "plugin.json did not follow the package version"
echo "ok: the sensor set is a workspace package the release plan tags as skillspector-included-v$pkg_version (no image); plugin.json follows the package version"

# --- nothing to measure ----------------------------------------------------

empty="$work/empty"
mkdir -p "$empty" && git -C "$empty" init -q
sensor "$empty"
expect_rc 0 "empty tree"
expect_out "nothing to check" "empty tree"
echo "ok: an empty tree says it has nothing to measure"

# --- rule 1: an unpinned include fails -------------------------------------

r="$work/r1"
repo "$r"
manifest "[{\"git\":\"$A_URL\",\"ref\":\"main\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" >"$r/.agents/harness/pinned-skills.md"
commit_all "$r" init
compose_json "alpha:acme/skills-a"
STUB_SKILLS="alpha" sensor "$r"
expect_rc 1 "branch ref"
expect_out "rule 1: .*include $A_URL has ref main" "branch ref"
manifest "[{\"git\":\"$A_URL\",\"ref\":\"${SHA1:0:12}\"}]" >"$r/.agents/harness/plugin.json"
sensor "$r"
expect_rc 1 "short sha"
expect_out "rule 1" "short sha"
manifest "[{\"git\":\"$A_URL\"}]" >"$r/.agents/harness/plugin.json"
sensor "$r"
expect_rc 1 "no ref"
expect_out "rule 1: .*<none>" "no ref"
manifest "[{\"git\":\"$A_URL\",\"ref\":\"${SHA1^^}\"}]" >"$r/.agents/harness/plugin.json"
sensor "$r"
expect_rc 1 "upper-case sha"
expect_out "rule 1" "upper-case sha"
expect_no_log "^docker" "an unpinned include is not scanned"
echo "ok: an unpinned include fails (branch, short SHA, no ref, upper case)"

# --- rule 2: a missing ledger entry fails ----------------------------------

manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"}]" >"$r/.agents/harness/plugin.json"
rm "$r/.agents/harness/pinned-skills.md"
sensor "$r"
expect_rc 1 "no ledger"
expect_out "rule 2: .*no ledger entry names $A_URL at $SHA1" "no ledger"
ledger "$A_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
sensor "$r"
expect_rc 1 "ledger names another sha"
expect_out "rule 2" "ledger names another sha"
ledger "${A_URL}-fork" "$SHA1" >"$r/.agents/harness/pinned-skills.md"
sensor "$r"
expect_rc 1 "ledger names a longer repository"
expect_out "rule 2" "ledger names a longer repository"
# the URL and the SHA in different entries do not make an entry
{ ledger "$A_URL" "$SHA2"; ledger "$B_URL" "$SHA1"; } >"$r/.agents/harness/pinned-skills.md"
sensor "$r"
expect_rc 1 "url and sha in different entries"
expect_out "rule 2" "url and sha in different entries"
# a shared ledger satisfies the rule for a seat manifest
mkdir -p "$r/seat/.agents/harness"
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"}]" >"$r/seat/.agents/harness/plugin.json"
rm "$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" >"$r/.agents/harness/pinned-skills.md"
sensor "$r"
expect_rc 1 "seat without a ledger of its own"
echo '{"shared_ledgers":[".agents/harness/pinned-skills.md"]}' >"$r/included-skills-policy.json"
sensor "$r"
expect_rc 0 "shared ledger"
echo "ok: a missing, mismatched or lookalike ledger entry fails; a shared ledger counts"

# --- rule 3: a dirty scan fails --------------------------------------------

STUB_SKILLS="alpha" STUB_DOCKER_EXIT=1 sensor "$r"
expect_rc 1 "dirty scan"
expect_out "SkillSpector reports active findings" "dirty scan"
STUB_SKILLS="alpha" STUB_DOCKER_EXIT=2 sensor "$r"
expect_rc 2 "scanner could not run"
echo "ok: a dirty scan fails (exit 1); a scan that did not complete is exit 2, not a pass"

# --- what is staged, and how ----------------------------------------------

STUB_SKILLS="alpha" sensor "$r"
expect_rc 0 "clean scan"
expect_log "^ynd compose seat --format json" "compose the harness"
expect_log "^ynd preview seat -v claude -o " "preview the harness"
expect_log "stage: acme/skills-a/a1b2c3d4e5f6/alpha/SKILL.md" "staged as org/repo/sha12/skill"
expect_log "docker run --rm --network none --volume .*:/scan:ro ghcr.io/eyelock/skillspector:[0-9.]+ gate \\." "scanner image run"
echo "ok: skills are staged as <org>/<repo>/<sha12>/<skill>/ and scanned with the pinned image"

# --- an unchanged include is not rescanned ---------------------------------

r="$work/r3"
repo "$r"
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"},{\"git\":\"$B_URL\",\"ref\":\"$SHA2\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" "$B_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
commit_all "$r" base
git -C "$r" tag base
compose_json "alpha:acme/skills-a" "beta:acme/skills-b" "mine:."

STUB_SKILLS="alpha beta" sensor "$r" --base base
expect_rc 0 "nothing changed"
expect_no_log "^ynd" "nothing changed: no ynd"
expect_no_log "^docker" "nothing changed: no scan"
expect_out "0 scan\(s\) run, incremental" "nothing changed"
echo "ok: an unchanged include is not rescanned (no ynd, no scanner)"

# one re-pinned include: only it is scanned
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA3\"},{\"git\":\"$B_URL\",\"ref\":\"$SHA2\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA3" "$B_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
STUB_SKILLS="alpha beta" sensor "$r" --base base
expect_rc 0 "re-pin"
expect_log "stage: acme/skills-a/c3d4e5f6a1b2/alpha/SKILL.md" "the re-pinned include is staged"
expect_no_log "skills-b" "the untouched include is not staged"
expect_out "incremental" "re-pin"
echo "ok: a re-pinned include is scanned alone"

# an added include
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"},{\"git\":\"$B_URL\",\"ref\":\"$SHA2\"},{\"git\":\"$A_URL\",\"ref\":\"$SHA3\",\"path\":\"extra\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" "$B_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
ledger "$A_URL" "$SHA3" >>"$r/.agents/harness/pinned-skills.md"
compose_json "alpha:acme/skills-a" "beta:acme/skills-b" "gamma:acme/skills-a/extra"
STUB_SKILLS="alpha beta gamma" sensor "$r" --base base
expect_rc 0 "added include"
expect_log "stage: acme/skills-a/c3d4e5f6a1b2/gamma/SKILL.md" "the added include is staged"
expect_no_log "stage: .*/(alpha|beta)/" "the unchanged includes are not staged"
echo "ok: an added include is scanned alone"

# --- what rescans everything ------------------------------------------------

manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"},{\"git\":\"$B_URL\",\"ref\":\"$SHA2\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" "$B_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
compose_json "alpha:acme/skills-a" "beta:acme/skills-b"

# 1. no base at all
STUB_SKILLS="alpha beta" sensor "$r"
expect_rc 0 "no base"
expect_log "stage: acme/skills-a/.*/alpha" "no base scans a"
expect_log "stage: acme/skills-b/.*/beta" "no base scans b"
expect_out "full \(no base ref given\)" "no base"

# 2. the scanner pin, which travels with the sensor set's pin in the manifest
sensor_inc() { jq -nc --arg ref "$1" --arg u "$SENSOR_URL" '{git: $u, ref: $ref, path: "skillspector-included"}'; }
with_sensor() { # <sensor set sha>
  manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"},{\"git\":\"$B_URL\",\"ref\":\"$SHA2\"},$(sensor_inc "$1")]" >"$r/.agents/harness/plugin.json"
}
rescan_case() { # <name> <reason>: everything is staged, and the reason says why
  STUB_SKILLS="alpha beta" sensor "$r" --base base
  expect_rc 0 "$1"
  expect_log "stage: acme/skills-a/.*/alpha" "$1 scans a"
  expect_log "stage: acme/skills-b/.*/beta" "$1 scans b"
  expect_out "full \\($2" "$1"
  echo "ok: $1 rescans every include"
}
ledger "$A_URL" "$SHA1" "$B_URL" "$SHA2" "$SENSOR_URL" "$SHA1" "$SENSOR_URL" "$SHA3" >"$r/.agents/harness/pinned-skills.md"
with_sensor "$SHA1"
commit_all "$r" "adopt the sensor set"
git -C "$r" tag -f base >/dev/null
compose_json "alpha:acme/skills-a" "beta:acme/skills-b"
STUB_SKILLS="alpha beta" sensor "$r" --base base
expect_rc 0 "sensor set at the same pin"
expect_no_log "^docker" "the sensor set at the same pin rescans nothing"
with_sensor "$SHA3"
rescan_case "a scanner-pin change (the sensor set re-pinned)" "the sensor set's pin"

# 3. either baseline, and the policy file
for f in .skillspector-baseline.yaml .skillspector-included-baseline.yaml included-skills-policy.json; do
  git -C "$r" checkout -q -- . && git -C "$r" clean -qfd
  with_sensor "$SHA1"
  case "$f" in *.json) echo '{"shared_ledgers":[]}' >"$r/$f" ;; *) printf 'version: 2\nrules: []\n' >"$r/$f" ;; esac
  rescan_case "a changed $f" "the .*changed"
done
echo "ok: a changed baseline, included-skills baseline or policy file rescans everything"

# --- in-repo includes are scanned from the tree ----------------------------

r="$work/r4"
repo "$r"
mkdir -p "$r/harnesses/seat/.agents/harness" "$r/skills/other"
printf -- '---\nname: other\ndescription: stub\n---\n# other\n' >"$r/skills/other/SKILL.md"
manifest '[{"git":"../..","pick":["skills/mine","skills/other"]}]' >"$r/harnesses/seat/.agents/harness/plugin.json"
printf 'version: 2\nrules: []\n' >"$r/.skillspector-baseline.yaml"
commit_all "$r" base
git -C "$r" tag base

sensor "$r" --base base
expect_rc 0 "in-repo unchanged"
expect_no_log "^docker" "in-repo skills the change does not touch are not scanned"
expect_no_log "^ynd" "in-repo includes need no ynd"
echo "# changed" >>"$r/skills/mine/SKILL.md"
sensor "$r" --base base
expect_rc 0 "in-repo changed"
expect_log "stage: skills/mine/SKILL.md" "the touched in-repo skill is scanned at its repository path"
expect_no_log "stage: skills/other" "the untouched one is not"
expect_log "baseline.yaml:ro" "the repository baseline is given to the scanner"
expect_no_log "^ynd" "in-repo includes need no ynd"
STUB_DOCKER_EXIT=1 sensor "$r" --base base
expect_rc 1 "in-repo dirty"
git -C "$r" checkout -q -- .
printf 'version: 2\nrules: []\n# touched\n' >"$r/.skillspector-baseline.yaml"
sensor "$r" --base base
expect_rc 0 "in-repo baseline changed"
expect_log "stage: skills/mine/SKILL.md" "a baseline change scans every in-repo skill"
expect_log "stage: skills/other/SKILL.md" "a baseline change scans every in-repo skill"
echo "ok: in-repo includes are scanned from the tree, at repository paths, against the repository baseline"

# an in-repo include that leaves the tree
manifest '[{"git":"../../.."}]' >"$r/harnesses/seat/.agents/harness/plugin.json"
sensor "$r" --base base
expect_rc 1 "in-repo include outside the tree"
expect_out "outside the tree" "in-repo include outside the tree"
echo "ok: an in-repo include that leaves the tree fails"

# --- assembly --------------------------------------------------------------

r="$work/r5"
repo "$r"
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" >"$r/.agents/harness/pinned-skills.md"
commit_all "$r" init
# a local skill of the same name does not exempt the included one: ynd merges them (the
# local file wins where both have one, the included skill's other files still ship), so the
# delivered tree is staged under the included source and scanned
compose_json "mine:acme/skills-a" "mine:seat"
STUB_SKILLS="mine" STUB_FILES="mine/references/api.md" sensor "$r"
expect_rc 0 "overridden, clean"
expect_log "^docker" "an included skill overridden by a local one is still scanned"
expect_log "stage: acme/skills-a/a1b2c3d4e5f6/mine/SKILL.md" "the delivered skill is staged under the included source"
expect_log "stage: acme/skills-a/a1b2c3d4e5f6/mine/references/api.md" "the included file that ships beside the local one is staged"
STUB_SKILLS="mine" STUB_FILES="mine/references/api.md" STUB_DOCKER_EXIT=1 sensor "$r"
expect_rc 1 "overridden, dirty"
expect_out "SkillSpector reports active findings" "an override cannot be used to skip the scan"
# the same under an incremental run: the re-pin of the include scans the overridden skill
git -C "$r" tag -f base >/dev/null
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA3\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA3" >"$r/.agents/harness/pinned-skills.md"
STUB_SKILLS="mine" STUB_FILES="mine/references/api.md" STUB_DOCKER_EXIT=1 sensor "$r" --base base
expect_rc 1 "overridden, re-pinned, dirty"
expect_out "incremental" "overridden, re-pinned"
git -C "$r" checkout -q -- .
# one name from two pinned sources is assembled and scanned for each source, by its declared source
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"},{\"git\":\"$B_URL\",\"ref\":\"$SHA2\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" "$B_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
compose_json "dup:acme/skills-a" "dup:acme/skills-b"
STUB_SKILLS="dup" sensor "$r"
expect_rc 0 "same name, two pinned sources, clean"
expect_log "stage: acme/skills-a/a1b2c3d4e5f6/dup/SKILL.md" "the name is staged under the first source"
expect_log "stage: acme/skills-b/b2c3d4e5f6a1/dup/SKILL.md" "the name is staged under the second source"
[[ "$(grep -c '^ynd preview .*solo-' "$STUB_LOG")" == 2 ]] || fail "each source should be previewed on its own"
STUB_SKILLS="dup" STUB_DOCKER_EXIT=1 sensor "$r"
expect_rc 1 "same name, two pinned sources, dirty"
expect_out "SkillSpector reports active findings" "a finding in either source fails the gate"
# two harnesses include the one name from two sources, one source pinned at a different commit
# in each: a solo preview is never reused for another include entry, so each staged commit holds
# the content built from that commit
r2="$work/r5b"
repo "$r2"
for h in h1:"$SHA2" h2:"$SHA3"; do
  mkdir -p "$r2/harnesses/${h%%:*}/.agents/harness"
  manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"},{\"git\":\"$B_URL\",\"ref\":\"${h#*:}\"}]" >"$r2/harnesses/${h%%:*}/.agents/harness/plugin.json"
  ledger "$A_URL" "$SHA1" "$B_URL" "${h#*:}" >"$r2/harnesses/${h%%:*}/.agents/harness/pinned-skills.md"
done
compose_json "dup:acme/skills-a" "dup:acme/skills-b"
STUB_SKILLS="dup" sensor "$r2"
expect_log "content: acme/skills-b/b2c3d4e5f6a1/dup/SKILL.md:# built-from: $SHA2" "the first harness stages the content built from its commit"
expect_log "content: acme/skills-b/c3d4e5f6a1b2/dup/SKILL.md:# built-from: $SHA3" "the second harness stages the content built from its own commit, not the first's"

# either source unpinned or unrecorded fails
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"},{\"git\":\"$B_URL\",\"ref\":\"main\"}]" >"$r/.agents/harness/plugin.json"
STUB_SKILLS="dup" sensor "$r"
expect_rc 1 "same name, second source unpinned"
expect_out "rule 1" "an unpinned source fails"
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"},{\"git\":\"$B_URL\",\"ref\":\"$SHA2\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" >"$r/.agents/harness/pinned-skills.md"
STUB_SKILLS="dup" sensor "$r"
expect_rc 1 "same name, second source unrecorded"
expect_out "rule 2" "an unrecorded source fails"
ledger "$A_URL" "$SHA1" "$B_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
# an included agent is staged and scanned as an included directory
compose_json "alpha:acme/skills-a"
jq '.artifacts.agents = [{"name":"helper","source":"acme/skills-a"}]' "$STUB_COMPOSE" >"$work/c.json" && mv "$work/c.json" "$STUB_COMPOSE"
manifest "[{\"git\":\"$A_URL\",\"ref\":\"$SHA1\"}]" >"$r/.agents/harness/plugin.json"
ledger "$A_URL" "$SHA1" >"$r/.agents/harness/pinned-skills.md"
STUB_SKILLS="alpha" STUB_AGENTS="helper" sensor "$r"
expect_rc 0 "agent"
expect_log "stage: acme/skills-a/a1b2c3d4e5f6/_agents/helper.md" "the agent is staged"
expect_log "--include acme/skills-a/a1b2c3d4e5f6/_agents" "the agent directory is scanned as a unit"
echo "ok: an overridden skill is still scanned, one name from two sources is scanned for each, included agents are scanned"

# --- the included-skills baseline is handed to the scanner ----------------------

printf 'version: 2\nrules: []\n' >"$r/.skillspector-included-baseline.yaml"
STUB_SKILLS="alpha" STUB_AGENTS="helper" sensor "$r"
expect_log "included-baseline.yaml:/baseline.yaml:ro" "the baseline is mounted"
expect_log "gate \\. --baseline /baseline.yaml" "the baseline is named"
echo "ok: the included-skills baseline is handed to the scanner"

# --- an include no compose source matches is never skipped in silence ----------

r="$work/r6"
repo "$r"
GL_URL="https://gitlab.example/group/sub/repo"
manifest "[{\"git\":\"$GL_URL\",\"ref\":\"$SHA1\"}]" >"$r/.agents/harness/plugin.json"
ledger "$GL_URL" "$SHA1" >"$r/.agents/harness/pinned-skills.md"
commit_all "$r" init
# ynd names the source differently from what the include's URL gives: nothing is attributed
compose_json "alpha:group/sub/repo" "mine:seat"
STUB_SKILLS="alpha mine" sensor "$r"
expect_rc 1 "unmatched include"
expect_out "rule 3: .*include sub/repo is added or re-pinned, but ynd compose attributes no skill" "an unmatched include names itself"
expect_out "sources ynd names: group/sub/repo, seat" "the message lists what ynd named"
expect_no_log "^docker" "nothing was staged to scan"
# the same through an incremental run: a re-pin is not a way past
git -C "$r" tag -f base >/dev/null
manifest "[{\"git\":\"$GL_URL\",\"ref\":\"$SHA2\"}]" >"$r/.agents/harness/plugin.json"
ledger "$GL_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
STUB_SKILLS="alpha mine" sensor "$r" --base base
expect_rc 1 "unmatched re-pinned include"
expect_out "include sub/repo is added or re-pinned" "an unmatched re-pinned include fails"
# an unchanged unmatched include is not selected, so it is not asked of
git -C "$r" checkout -q -- .
sensor "$r" --base base
expect_rc 0 "unmatched but unchanged"
# a policy that lists it as bringing no artifacts lets it through
echo '{"artifactless_includes":["sub/repo"]}' >"$r/included-skills-policy.json"
manifest "[{\"git\":\"$GL_URL\",\"ref\":\"$SHA2\"}]" >"$r/.agents/harness/plugin.json"
ledger "$GL_URL" "$SHA2" >"$r/.agents/harness/pinned-skills.md"
STUB_SKILLS="alpha mine" sensor "$r"
expect_rc 0 "listed as artifactless"
# the sensor set itself brings sensors and no artifacts: adding or re-pinning it passes
rm "$r/included-skills-policy.json"
manifest "[$(sensor_inc "$SHA1")]" >"$r/.agents/harness/plugin.json"
ledger "$SENSOR_URL" "$SHA1" >"$r/.agents/harness/pinned-skills.md"
compose_json "mine:seat"
STUB_SKILLS="mine" sensor "$r"
expect_rc 0 "the sensor set on its own"
expect_out "0 scan\(s\) run" "the sensor set brings nothing to scan"
expect_no_log "^docker" "the sensor set is not scanned"
echo "ok: an added or re-pinned include no compose source matches fails by name; the sensor set and a listed include pass"

# --- delegates_to: a remote delegate is pinned, ledgered and scanned -----------

# The delegate's repository is a local one, reached through git's url rewriting, so its
# URL is the one the manifest names and the fetch is real.
D_URL="https://github.com/acme/delegate-a"
drepo="$work/delegate-src"
rm -rf "$drepo" && mkdir -p "$drepo/seats/w/.agents/harness" && git -C "$drepo" init -q -b main
echo '{"name":"w","version":"0.1.0"}' >"$drepo/seats/w/.agents/harness/plugin.json"
commit_all "$drepo" "delegate"
DSHA="$(git -C "$drepo" rev-parse HEAD)"
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$drepo.insteadOf" GIT_CONFIG_VALUE_0="$D_URL"
dmanifest() { jq -n --arg r "$1" --arg u "$D_URL" '{name: "h", version: "0.1.0", delegates_to: [({git: $u, path: "seats/w"} + (if $r == "" then {} else {ref: $r} end))]}'; }

d="$work/d1"
repo "$d"
dmanifest "$DSHA" >"$d/.agents/harness/plugin.json"
ledger "$D_URL" "$DSHA" >"$d/.agents/harness/pinned-skills.md"
commit_all "$d" init
STUB_SKILLS="wskill" sensor "$d"
expect_rc 0 "pinned, ledgered, scanned delegate"
expect_log "^ynd preview .*delegate-1/seats/w -v claude" "the delegate's own harness is assembled"
expect_log "stage: acme/delegate-a/${DSHA:0:12}/_delegate/seats/w/wskill/SKILL.md" "the delegate's skills are staged"
expect_log "^docker run" "the delegate is scanned"
expect_out "1 remote delegate" "the delegate is counted"
# the scan is not skipped, and its result counts
STUB_SKILLS="wskill" STUB_DOCKER_EXIT=1 sensor "$d"
expect_rc 1 "dirty delegate"
expect_out "SkillSpector reports active findings" "dirty delegate"
# rule 1: a branch, a short SHA, none
for bad in main "${DSHA:0:12}" ""; do
  dmanifest "$bad" >"$d/.agents/harness/plugin.json"
  STUB_SKILLS="wskill" sensor "$d"
  expect_rc 1 "unpinned delegate ($bad)"
  expect_out "rule 1: .*delegate $D_URL" "unpinned delegate ($bad)"
  expect_no_log "^docker" "an unpinned delegate is not scanned"
done
# rule 2: no ledger entry
dmanifest "$DSHA" >"$d/.agents/harness/plugin.json"
ledger "$D_URL" "$SHA1" >"$d/.agents/harness/pinned-skills.md"
STUB_SKILLS="wskill" sensor "$d"
expect_rc 1 "unrecorded delegate"
expect_out "rule 2: .*no ledger entry names delegate $D_URL at $DSHA" "unrecorded delegate"
# an in-repo delegate has no ref to pin and is not checked here
jq -n '{name:"h",version:"0.1.0",delegates_to:[{git:".",path:"harnesses/x"}]}' >"$d/.agents/harness/plugin.json"
STUB_SKILLS="wskill" sensor "$d"
expect_rc 0 "in-repo delegate"
# rule 1: a git value that git would read as an option, or a helper transport, is refused unfetched
dmanifest "$DSHA" >"$d/.agents/harness/plugin.json"
ledger "$D_URL" "$DSHA" >"$d/.agents/harness/pinned-skills.md"
for evil in "--upload-pack=touch $work/pwned;" "-c core.x=y" "ext::sh -c 'touch $work/pwned'" "file:///tmp/x"; do
  jq -n --arg u "$evil" --arg r "$DSHA" '{name:"h",version:"0.1.0",delegates_to:[{git:$u,ref:$r,path:"seats/w"}]}' >"$d/.agents/harness/plugin.json"
  ledger "$evil" "$DSHA" >"$d/.agents/harness/pinned-skills.md"
  STUB_SKILLS="wskill" sensor "$d"
  expect_rc 1 "unsafe delegate git ($evil)"
  expect_out "rule 1: .*is not an https:// or ssh URL" "unsafe delegate git ($evil)"
  [[ ! -e "$work/pwned" ]] || fail "unsafe delegate git ($evil): a command ran"
  expect_no_log "^docker" "an unsafe delegate is not scanned"
done
dmanifest "$DSHA" >"$d/.agents/harness/plugin.json"
ledger "$D_URL" "$DSHA" >"$d/.agents/harness/pinned-skills.md"
# rule 3: a delegate whose path is missing at that commit, and one that delivers nothing
jq -n --arg u "$D_URL" --arg r "$DSHA" '{name:"h",version:"0.1.0",delegates_to:[{git:$u,ref:$r,path:"seats/none"}]}' >"$d/.agents/harness/plugin.json"
STUB_SKILLS="wskill" sensor "$d"
expect_rc 1 "delegate with a missing path"
expect_out "rule 3: .*has no directory seats/none" "delegate with a missing path"
expect_no_log "^docker" "a delegate with a missing path is not scanned"
dmanifest "$DSHA" >"$d/.agents/harness/plugin.json"
STUB_SKILLS="" sensor "$d"
expect_rc 1 "delegate that delivers nothing"
expect_out "rule 3: .*delivers no skill, agent, rule or command to scan" "delegate that delivers nothing"
echo "ok: a remote delegate must be pinned to a full SHA, recorded in the ledger and scanned; an in-repo one is not checked"

# an unchanged delegate is not rescanned; an added or re-pinned one is
dmanifest "$DSHA" >"$d/.agents/harness/plugin.json"
ledger "$D_URL" "$DSHA" >"$d/.agents/harness/pinned-skills.md"
git_q -C "$d" add -A && git_q -C "$d" commit -q --allow-empty -m "delegate recorded"
STUB_SKILLS="wskill" sensor "$d" --base HEAD
expect_rc 0 "unchanged delegate"
expect_no_log "^docker" "an unchanged delegate is not rescanned"
jq '.delegates_to[0].model = "opus"' "$d/.agents/harness/plugin.json" >"$work/m.json" && mv "$work/m.json" "$d/.agents/harness/plugin.json"
STUB_SKILLS="wskill" sensor "$d" --base HEAD
expect_rc 0 "changed delegate entry"
expect_log "^docker run" "a changed delegate entry is rescanned"
echo "ok: an unchanged delegate is not rescanned; a changed one is"

# --- LIVE: the real ynd and the pinned scanner -----------------------------

if [[ "${LIVE:-}" == 1 ]]; then
  bash "$here/live.sh" || fail "live run"
else
  echo "skipped: LIVE=1 runs the real ynd and scanner image (needs both, and the network)"
fi
echo "all passed"
