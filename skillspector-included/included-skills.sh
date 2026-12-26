#!/usr/bin/env bash
# included-skills.sh: the command of the skillspector-included ynh sensor.
#
# Checks every git include of every harness manifest in the tree it is run in
# (the tree under test, as ynh runs a command sensor):
#
#   rule 1  a remote include's `ref` is a full 40-hex commit SHA;
#   rule 2  a ledger entry names the include's URL and the same SHA;
#   rule 3  the skills (and agents, rules, commands) it brings in, as assembled
#           by `ynd compose` and `ynd preview`, are scanned clean by SkillSpector
#           (ghcr.io/eyelock/skillspector at an exact version). Only includes the
#           change adds or re-pins are scanned, unless something that could change
#           the outcome has changed, which scans them all.
#
# A remote `delegates_to` entry (a whole harness brought in from another repository) is
# held to the same three rules as an include: pinned, ledgered and scanned. Its harness is
# fetched at the pinned commit and assembled with `ynd preview`, and what that delivers is scanned.
#
# An added or re-pinned include to which ynd compose attributes nothing fails, so an
# include that cannot be matched to its compose source is never skipped in silence. The
# sensor set itself, which brings sensors and no artifacts, is the one built-in exception.
#
# In-repo includes (`.` and `../..`) have no ref to pin: their skills are scanned
# from the tree, against the repository's own baseline, when the change touches them.
#
# Exit 0: pass. Exit 1: at least one rule failed. Exit 2: could not be checked
# (a tool is missing, the preview or the scan did not complete).
#
# Usage: included-skills.sh [--base <ref>] [--policy <file>] [--help]
set -euo pipefail

# The scanner pin. It travels with this sensor set: the sensor set's own pin in
# a harness's includes is what a scanner bump changes, and that rescans everything.
# plugin.json's version_command names the same image (the tests check they agree).
SCANNER_IMAGE="${INCLUDED_SKILLS_IMAGE:-ghcr.io/eyelock/skillspector:1.1.0}"

# How a consumer includes this sensor set, to spot it being re-pinned.
SENSOR_SET_REPO="eyelock/actions"
SENSOR_SET_PATH="skillspector-included"

POLICY_FILE="included-skills-policy.json"
BASE="${INCLUDED_SKILLS_BASE:-}"

usage() {
  cat <<'EOF'
usage: included-skills.sh [--base <ref>] [--policy <file>]

Run in the tree to measure. Reads included-skills-policy.json from it (optional):

  {
    "base": "origin/develop",                          ref to diff against (default: none, scan everything)
    "ledger": "pinned-skills.md",                      ledger file name, beside each manifest
    "shared_ledgers": [".agents/harness/pinned-skills.md"],  further ledgers any manifest may use
    "baseline": ".skillspector-baseline.yaml",         accepted findings in in-repo skills
    "included_baseline": ".skillspector-included-baseline.yaml",  accepted findings in included skills
    "exclude": ["tests/fixtures/*"],                   manifest paths to skip (shell globs)
    "artifactless_includes": ["acme/hooks-only"]       includes (org/repo[/path]) that bring no skills, agents, rules or commands
  }

The base is taken from --base, then $INCLUDED_SKILLS_BASE, then the policy. Without one
every include is scanned. $INCLUDED_SKILLS_IMAGE replaces the scanner image (for tests).
Needs bash, git and jq; ynd and docker when a scan is due.
EOF
}

die() {
  echo "included-skills: $*" >&2
  exit 2
}

FAILS=0
fail() {
  echo "FAIL: $*"
  FAILS=$((FAILS + 1))
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) [[ $# -ge 2 ]] || die "--base needs a ref"; BASE="$2"; shift 2 ;;
    --policy) [[ $# -ge 2 ]] || die "--policy needs a file"; POLICY_FILE="$2"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done

command -v git >/dev/null 2>&1 || die "git is needed"
command -v jq >/dev/null 2>&1 || die "jq is needed"

ROOT="$(pwd -P)"

# ---------------------------------------------------------------- policy

policy() { # <jq filter> <default>: a policy value, or the default when absent
  local v=""
  if [[ -f "$POLICY_FILE" ]]; then v="$(jq -r "$1 // empty" "$POLICY_FILE")"; fi
  echo "${v:-$2}"
}

if [[ -f "$POLICY_FILE" ]]; then
  jq -e 'type == "object"' "$POLICY_FILE" >/dev/null 2>&1 || die "$POLICY_FILE is not a JSON object"
fi
LEDGER_NAME="$(policy '.ledger' 'pinned-skills.md')"
BASELINE="$(policy '.baseline' '.skillspector-baseline.yaml')"
INCLUDED_BASELINE="$(policy '.included_baseline' '.skillspector-included-baseline.yaml')"
if [[ -z "$BASE" ]]; then
  BASE="$(policy '.base' '')"
fi

# ------------------------------------------------------------------ base

RESCAN_ALL=0
RESCAN_REASONS=""
rescan_all() {
  RESCAN_ALL=1
  RESCAN_REASONS="${RESCAN_REASONS:+$RESCAN_REASONS; }$1"
}

if [[ -z "$BASE" ]]; then
  rescan_all "no base ref given"
elif ! git rev-parse --verify --quiet "$BASE^{commit}" >/dev/null 2>&1; then
  die "base ref $BASE is not in this checkout (a shallow clone needs it fetched: git fetch --depth=1 origin <sha>)"
fi

# differs_from_base <path>: true when the file differs from the base's, or is
# present on only one side.
differs_from_base() {
  local p="$1"
  if git cat-file -e "$BASE:$p" 2>/dev/null; then
    [[ -f "$p" ]] || return 0
    if git show "$BASE:$p" | cmp -s - "$p"; then return 1; fi
    return 0
  else
    [[ -f "$p" ]]
  fi
}

# ------------------------------------------------------------- helpers

norm_url() { # https://github.com/o/r.git, git@github.com:o/r -> github.com/o/r
  local u="${1%/}"
  u="${u%.git}"
  u="${u#https://}"
  u="${u#http://}"
  u="${u#ssh://}"
  u="${u#git@}"
  echo "${u/://}"
}

src_key() { # <url> <path>: the source ynd compose names, org/repo[/path]
  local n repo rest org p k
  n="$(norm_url "$1")"
  repo="${n##*/}"
  rest="${n%/*}"
  org="${rest##*/}"
  p="${2#/}"
  p="${p%/}"
  k="$org/$repo"
  if [[ -n "$p" ]]; then k="$k/$p"; fi
  echo "$k"
}

is_local_git() { [[ "$1" == . || "$1" == .* ]]; }

# ledger_has <ledger dir> <url> <sha>: a paragraph of a ledger names both. The
# ledger is the manifest's own (beside it) or one of the policy's shared ledgers.
ledger_has() {
  local dir="$1" url sha="$3" f
  url="$(norm_url "$2")"
  local -a files=("$dir/$LEDGER_NAME")
  if [[ -f "$POLICY_FILE" ]]; then
    while IFS= read -r f; do
      if [[ -n "$f" ]]; then files+=("$f"); fi
    done < <(jq -r '.shared_ledgers // [] | .[]' "$POLICY_FILE")
  fi
  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    # The URL must not run on into a longer repository name.
    if awk -v url="$url" -v sha="$sha" '
      BEGIN { re = url; gsub(/[.]/, "\\.", re); re = re "([^A-Za-z0-9._/-]|$)" }
      function check() { if (para != "" && index(para, sha) && match(para, re)) found = 1 }
      /^[[:space:]]*$/ { check(); para = ""; next }
      { para = para "\n" $0 }
      END { check(); exit !found }
    ' "$f"; then
      return 0
    fi
  done
  return 1
}

artifactless_ok() { # <key>: the policy lists this include as bringing no artifacts
  [[ -f "$POLICY_FILE" ]] || return 1
  jq -e --arg k "$1" '(.artifactless_includes // []) | index($k) != null' "$POLICY_FILE" >/dev/null
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/included-skills.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# --------------------------------------------------------------- manifests

MANIFESTS="$WORK/manifests"
find_manifests() {
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    {
      git ls-files -- '.agents/harness/plugin.json' '*/.agents/harness/plugin.json'
      git ls-files --others --exclude-standard -- '.agents/harness/plugin.json' '*/.agents/harness/plugin.json'
    } | sort -u
  else
    find . -path ./node_modules -prune -o -path '*/.agents/harness/plugin.json' -print | sed 's|^\./||' | sort -u
  fi
}
EXCLUDES="$WORK/excludes"
if [[ -f "$POLICY_FILE" ]]; then jq -r '.exclude // [] | .[]' "$POLICY_FILE" >"$EXCLUDES"; else : >"$EXCLUDES"; fi
: >"$MANIFESTS"
while IFS= read -r m; do
  [[ -n "$m" && -f "$m" ]] || continue
  skip=0
  while IFS= read -r pat; do
    if [[ -n "$pat" ]]; then
      # shellcheck disable=SC2254 # the policy's globs are meant to be patterns
      case "$m" in $pat) skip=1 ;; esac
    fi
  done <"$EXCLUDES"
  if [[ "$skip" == 0 ]]; then echo "$m" >>"$MANIFESTS"; fi
done < <(find_manifests)

if [[ ! -s "$MANIFESTS" ]]; then
  echo "included-skills: no harness manifest (.agents/harness/plugin.json) in $ROOT: nothing to check."
  exit 0
fi

INCLUDES_JQ='[(.includes // [])[] | select(.git != null)]'
DELEGATES_JQ='[(.delegates_to // [])[] | select(.git != null)]'
# shellcheck disable=SC2016 # jq variables, not shell ones
SENSOR_SET_JQ='[.[] | select((.git | sub("[.]git$"; "") | sub("/$"; "") | endswith($repo)) and ((.path // "") | sub("^/"; "") | sub("/$"; "")) == $path)]'

# base_includes <manifest>: the git includes the base had, as a JSON array.
base_includes() {
  if [[ -n "$BASE" ]] && git cat-file -e "$BASE:$1" 2>/dev/null; then
    git show "$BASE:$1" | jq -cS "$INCLUDES_JQ"
  else
    echo '[]'
  fi
}

# base_delegates <manifest>: the git delegates_to entries the base had, as a JSON array.
base_delegates() {
  if [[ -n "$BASE" ]] && git cat-file -e "$BASE:$1" 2>/dev/null; then
    git show "$BASE:$1" | jq -cS "$DELEGATES_JQ"
  else
    echo '[]'
  fi
}

# -------------------------------------------- what could change every outcome

if [[ -n "$BASE" ]]; then
  if [[ -f "$POLICY_FILE" ]] || git cat-file -e "$BASE:$POLICY_FILE" 2>/dev/null; then
    if differs_from_base "$POLICY_FILE"; then rescan_all "the policy file changed"; fi
  fi
  if differs_from_base "$BASELINE"; then rescan_all "the baseline ($BASELINE) changed"; fi
  if differs_from_base "$INCLUDED_BASELINE"; then rescan_all "the included-skills baseline ($INCLUDED_BASELINE) changed"; fi
  while IFS= read -r m; do
    head_set="$(jq -cS "$INCLUDES_JQ | $SENSOR_SET_JQ" --arg repo "$SENSOR_SET_REPO" --arg path "$SENSOR_SET_PATH" "$m")"
    base_set="$(base_includes "$m" | jq -cS "$SENSOR_SET_JQ" --arg repo "$SENSOR_SET_REPO" --arg path "$SENSOR_SET_PATH")"
    if [[ "$head_set" != "$base_set" ]]; then
      rescan_all "the sensor set's pin (and so the scanner's) changed in $m"
    fi
  done <"$MANIFESTS"
fi

# ----------------------------------------------------------- rules 1, 2, 3

STAGE="$WORK/stage"          # included skills, as assembled: <org>/<repo>/<sha12>/<skill>/
INSTAGE="$WORK/instage"      # in-repo skills from the tree, at their repository paths
STAGE_INCLUDES="$WORK/stage-includes"
INREPO="$WORK/inrepo"
mkdir -p "$STAGE" "$INSTAGE"
: >"$STAGE_INCLUDES"
: >"$INREPO"
NINCLUDES=0
NREMOTE_SELECTED=0
SEP=$'\x1f'

in_base() { # <entry json> <base list json>
  jq -e --argjson e "$1" 'any(.[]; . == $e)' <<<"$2" >/dev/null
}

tree_changed() { # <repo-relative dir>: the change touches it
  [[ -n "$(git diff --name-only "$BASE" -- "$1" 2>/dev/null)" ]] && return 0
  [[ -n "$(git ls-files --others --exclude-standard -- "$1" 2>/dev/null)" ]]
}

# solo_preview <manifest dir> <source key> <entries file>: preview of the harness with only
# the one remote include of that source, printed as its directory. ynd names no commit for an
# artifact, so when two includes deliver one name the combined preview cannot say whose files
# are whose; the include's declared source can, so each is assembled on its own.
solo_preview() {
  local mdir="$1" key="$2" entries="$3" dir entry id
  entry="$(jq -c --arg k "$key" 'select(.key == $k) | .entry' "$entries" | head -n1)"
  # keyed by the manifest and the whole include entry (ref and pick, not the source alone), so
  # a preview is only ever reused for the very include it was built from
  id="$(printf '%s\n%s' "$mdir" "$entry" | cksum | tr -c '0-9' '_')"
  dir="$WORK/solo-$(printf '%s' "$key" | tr -c 'A-Za-z0-9' '_')-$id"
  if [[ ! -d "$dir/out" ]]; then
    mkdir -p "$dir/h/.agents/harness"
    printf '%s\n' "$entry" |
      jq -s --slurpfile m "$mdir/.agents/harness/plugin.json" \
        '{name: ($m[0].name // "solo"), version: ($m[0].version // "0.0.0"), includes: .}' >"$dir/h/.agents/harness/plugin.json"
    ynd preview "$dir/h" -v claude -o "$dir/out" >/dev/null 2>"$WORK/ynd.err" || {
      cat "$WORK/ynd.err" >&2
      return 1
    }
  fi
  echo "$dir/out"
}

stage_remote() { # <manifest dir> <keys file: key|ref lines> <all keys file> <entries file>
  local mdir="$1" keys="$2" allkeys="$3" entries="$4" prev compose sel all kind name source key ref org repo rest sha12 dest src solo base_prev
  compose="$WORK/compose.json"
  prev="$WORK/preview-$NREMOTE_SELECTED"
  command -v ynd >/dev/null 2>&1 || die "ynd is needed to assemble the included skills (it ships with ynh)"
  ynd compose "$mdir" --format json >"$compose" 2>"$WORK/ynd.err" || {
    cat "$WORK/ynd.err" >&2
    die "ynd compose $mdir failed"
  }
  ynd preview "$mdir" -v claude -o "$prev" >/dev/null 2>"$WORK/ynd.err" || {
    cat "$WORK/ynd.err" >&2
    die "ynd preview $mdir failed"
  }
  sel="$(cut -d'|' -f1 "$keys" | jq -R . | jq -sc .)"
  all="$(jq -R . "$allkeys" | jq -sc .)"

  # A selected include must be attributable: at least one artifact of the compose has
  # its key as its source. One that has none would otherwise be skipped without a word,
  # and the gate would pass it. It fails unless it is the sensor set itself (which brings
  # sensors and no artifacts) or the policy lists it as bringing none.
  while IFS= read -r key; do
    [[ -n "$key" ]] || continue
    if jq -e --arg k "$key" 'any(.artifacts[]?[]?; .source == $k)' "$compose" >/dev/null; then continue; fi
    if [[ "$key" == "$SENSOR_SET_REPO/$SENSOR_SET_PATH" ]] || artifactless_ok "$key"; then continue; fi
    fail "rule 3: $mdir: include $key is added or re-pinned, but ynd compose attributes no skill, agent, rule or command to it, so nothing of it can be scanned; if it brings none, list it in $POLICY_FILE under \"artifactless_includes\" (sources ynd names: $(jq -r '[.artifacts[]?[]?.source] | unique | join(", ")' "$compose"))"
  done < <(cut -d'|' -f1 "$keys")

  # What is scanned is what the preview delivers under a name. With one included
  # source naming it, a local skill of the same name does not exempt it: ynd merges
  # the two (the local file wins where both have one, and the included skill's other
  # files still ship), so the merged tree is staged and scanned whole. With two
  # sources naming it (MULTI), each is staged from a solo preview holding only that
  # include, so a local skill of the same name is not in what is staged and its files
  # are not scanned here; they are in the pull request, which is reviewed as code.
  while IFS="$SEP" read -r kind name source; do
    [[ -n "$kind" ]] || continue
    solo=""
    if [[ "$kind" == MULTI* ]]; then
      kind="${kind#MULTI:}"
      solo="$(solo_preview "$mdir" "$source" "$entries")" || { fail "$mdir: $name from $source could not be assembled on its own (ynd preview failed)"; continue; }
    fi
    key="$source"
    ref="$(awk -F'|' -v k="$key" '$1 == k { print $2; exit }' "$keys")"
    org="${key%%/*}"
    rest="${key#*/}"
    repo="${rest%%/*}"
    sha12="${ref:0:12}"
    base_prev="${solo:-$prev}"
    if [[ "$kind" == skills ]]; then
      src="$base_prev/.claude/skills/$name"
      dest="$STAGE/$org/$repo/$sha12/$name"
      [[ -d "$src" ]] || { fail "$mdir: skill $name is not in the assembled preview"; continue; }
    else
      src="$base_prev/.claude/$kind/$name.md"
      dest="$STAGE/$org/$repo/$sha12/_$kind/$name.md"
      [[ -f "$src" ]] || { fail "$mdir: $kind $name is not in the assembled preview"; continue; }
      echo "$org/$repo/$sha12/_$kind" >>"$STAGE_INCLUDES"
    fi
    if [[ -e "$dest" ]]; then
      if ! diff -rq "$src" "$dest" >/dev/null 2>&1; then
        fail "$mdir: $kind $name from $key at $sha12 assembles differently than in another harness"
      fi
      continue
    fi
    mkdir -p "$(dirname "$dest")"
    cp -RP "$src" "$dest"
  done < <(jq -r --argjson sel "$sel" --argjson all "$all" '
    [.artifacts | to_entries[] | .key as $k | .value[] | {kind: $k, name: .name, source: .source}]
    | group_by([.kind, .name])[]
    | . as $g
    | ($g | map(.source) | unique | map(select(. as $s | $all | index($s) != null))) as $remote
    | if ($remote | length) == 0 then empty
      elif ($remote | length) > 1 then
        $remote[] | select(. as $s | $sel | index($s) != null)
        | ["MULTI:" + $g[0].kind, $g[0].name, .] | join("\u001f")
      else
        $remote[0] | select(. as $s | $sel | index($s) != null)
        | [$g[0].kind, $g[0].name, .] | join("\u001f")
      end' "$compose")
}

stage_delegates() { # <delegates file: key|ref|git|path lines>
  local dels="$1" key ref git path org repo rest sha12 dir prev base dest kind d n
  command -v ynd >/dev/null 2>&1 || die "ynd is needed to assemble the delegates (it ships with ynh)"
  while IFS='|' read -r key ref git path; do
    [[ -n "$key" ]] || continue
    org="${key%%/*}"
    rest="${key#*/}"
    repo="${rest%%/*}"
    sha12="${ref:0:12}"
    NDELEGATES_SCANNED=$((NDELEGATES_SCANNED + 1))
    dir="$WORK/delegate-$NDELEGATES_SCANNED"
    prev="$WORK/delegate-preview-$NDELEGATES_SCANNED"
    git init -q "$dir"
    git -C "$dir" fetch -q --depth=1 -- "$git" "$ref" 2>"$WORK/git.err" || { cat "$WORK/git.err" >&2; die "could not fetch delegate $git at $ref"; }
    git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
    base="$dir/${path#/}"
    [[ -d "$base" ]] || { fail "rule 3: delegate $git at $ref has no directory ${path:-.}"; continue; }
    ynd preview "$base" -v claude -o "$prev" >/dev/null 2>"$WORK/ynd.err" || {
      cat "$WORK/ynd.err" >&2
      die "ynd preview of delegate $git at $ref failed"
    }
    dest="$STAGE/$org/$repo/$sha12/_delegate${path:+/${path#/}}"
    mkdir -p "$dest"
    if [[ -d "$prev/.claude/skills" ]]; then
      for d in "$prev"/.claude/skills/*/; do
        [[ -d "$d" ]] || continue
        cp -RP "$d" "$dest/$(basename "$d")"
      done
    fi
    for kind in agents rules commands; do
      [[ -d "$prev/.claude/$kind" ]] || continue
      mkdir -p "$dest/_$kind"
      cp -RP "$prev/.claude/$kind/." "$dest/_$kind/"
      echo "${dest#"$STAGE"/}/_$kind" >>"$STAGE_INCLUDES"
    done
    n="$(find "$dest" -type f | wc -l | tr -d ' ')"
    # A delegate that delivers no file at all cannot be told from one the assembly lost.
    [[ "$n" -gt 0 ]] || fail "rule 3: delegate $git at $ref delivers no skill, agent, rule or command to scan"
  done <"$dels"
}

DELEGATES_SEL="$WORK/delegates-selected"
: >"$DELEGATES_SEL"
NDELEGATES=0
NDELEGATES_SCANNED=0
SUMMARY_MANIFESTS=0
while IFS= read -r manifest; do
  SUMMARY_MANIFESTS=$((SUMMARY_MANIFESTS + 1))
  mdir="$(dirname "$(dirname "$(dirname "$manifest")")")"
  jq -e . "$manifest" >/dev/null 2>&1 || { fail "$manifest is not valid JSON"; continue; }
  base_list="$(base_includes "$manifest")"
  if [[ -n "$BASE" ]] && ! git cat-file -e "$BASE:$manifest" 2>/dev/null; then
    new_manifest=1
  else
    new_manifest=0
  fi
  keys="$WORK/keys-$SUMMARY_MANIFESTS"
  : >"$keys"
  allkeys="$WORK/allkeys-$SUMMARY_MANIFESTS"
  : >"$allkeys"
  entries="$WORK/entries-$SUMMARY_MANIFESTS"
  : >"$entries"

  while IFS="$SEP" read -r git ref path entry <&3; do
    NINCLUDES=$((NINCLUDES + 1))
    if [[ "$new_manifest" == 1 ]] || ! in_base "$entry" "$base_list"; then
      changed=1
    else
      changed=0
    fi
    if ! is_local_git "$git"; then
      src_key "$git" "$path" >>"$allkeys"
      jq -nc --arg k "$(src_key "$git" "$path")" --argjson e "$entry" '{key: $k, entry: $e}' >>"$entries"
    fi
    if is_local_git "$git"; then
      # In-repo: the pull request is the pin. Scan its skills from the tree.
      dir="$(cd "$mdir/$git" 2>/dev/null && pwd -P)" || { fail "$manifest: in-repo include $git does not resolve"; continue; }
      if [[ "$dir" != "$ROOT" && "$dir" != "$ROOT"/* ]]; then
        fail "$manifest: in-repo include $git resolves outside the tree under test"
        continue
      fi
      if [[ -n "$path" ]]; then dir="$dir/${path#/}"; fi
      skill_dirs="$(jq -r 'if (.pick // null) != null then .pick[] else empty end' <<<"$entry")"
      if [[ -z "$skill_dirs" ]]; then
        skill_dirs="$(cd "$dir" 2>/dev/null && find skills -mindepth 2 -maxdepth 2 -name SKILL.md 2>/dev/null | sed 's|/SKILL.md$||' | sort)"
      fi
      while IFS= read -r s; do
        [[ -n "$s" ]] || continue
        abs="$dir/$s"
        [[ -f "$abs/SKILL.md" ]] || continue
        rel="${abs#"$ROOT"/}"
        if [[ "$RESCAN_ALL" == 1 || "$changed" == 1 ]] || tree_changed "$rel"; then
          echo "$rel" >>"$INREPO"
        fi
      done <<<"$skill_dirs"
      continue
    fi

    # Remote include. Rule 1.
    ok1=1
    if ! [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then
      ok1=0
      shown="${ref:-<none>}"
      fail "rule 1: $manifest: include $git has ref $shown, not a full 40-hex commit SHA"
    fi
    # Rule 2.
    if [[ "$ok1" == 1 ]]; then
      if ! ledger_has "$(dirname "$manifest")" "$git" "$ref"; then
        fail "rule 2: $manifest: no ledger entry names $git at $ref (looked in $(dirname "$manifest")/$LEDGER_NAME and the shared ledgers)"
      fi
    fi
    # Rule 3: select.
    if [[ "$ok1" == 1 && ( "$RESCAN_ALL" == 1 || "$changed" == 1 ) ]]; then
      key="$(src_key "$git" "$path")"
      prior="$(grep -F -- "$key|" "$keys" | head -n1 | cut -d'|' -f2 || true)"
      if [[ -n "$prior" && "$prior" != "$ref" ]]; then
        fail "$manifest: $key is included at two commits ($prior and $ref); ynd names no commit, so the assembled skills cannot be told apart"
      elif [[ -z "$prior" ]]; then
        echo "$key|$ref" >>"$keys"
      fi
    fi
  done 3< <(jq -r "$INCLUDES_JQ | .[] | [.git, (.ref // \"\"), (.path // \"\"), tojson] | join(\"\\u001f\")" "$manifest")


  # Remote delegates_to entries: the same three rules as a remote include.
  base_dlist="$(base_delegates "$manifest")"
  while IFS="$SEP" read -r git ref path entry <&3; do
    if is_local_git "$git"; then continue; fi
    NDELEGATES=$((NDELEGATES + 1))
    if [[ "$new_manifest" == 1 ]] || ! in_base "$entry" "$base_dlist"; then changed=1; else changed=0; fi
    ok1=1
    if ! [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then
      ok1=0
      fail "rule 1: $manifest: delegate $git has ref ${ref:-<none>}, not a full 40-hex commit SHA"
    fi
    # The URL is handed to git fetch: only a plain https/ssh URL is fetched, so a value led by
    # a dash (read as an option, such as --upload-pack=<cmd>) or a helper transport (ext::<cmd>)
    # never reaches git.
    if ! [[ "$git" =~ ^(https://|ssh://|[A-Za-z0-9._-]+@[A-Za-z0-9.-]+:)[^[:space:]]+$ ]]; then
      ok1=0
      fail "rule 1: $manifest: delegate git $git is not an https:// or ssh URL, so it is not fetched"
    fi
    if [[ "$ok1" == 1 ]] && ! ledger_has "$(dirname "$manifest")" "$git" "$ref"; then
      fail "rule 2: $manifest: no ledger entry names delegate $git at $ref (looked in $(dirname "$manifest")/$LEDGER_NAME and the shared ledgers)"
    fi
    if [[ "$ok1" == 1 && ( "$RESCAN_ALL" == 1 || "$changed" == 1 ) ]]; then
      key="$(src_key "$git" "$path")"
      grep -qxF -- "$key|$ref|$git|$path" "$DELEGATES_SEL" || echo "$key|$ref|$git|$path" >>"$DELEGATES_SEL"
    fi
  done 3< <(jq -r "$DELEGATES_JQ | .[] | [.git, (.ref // \"\"), (.path // \"\"), tojson] | join(\"\\u001f\")" "$manifest")
  if [[ -s "$keys" ]]; then
    NREMOTE_SELECTED=$((NREMOTE_SELECTED + 1))
    stage_remote "$mdir" "$keys" "$allkeys" "$entries"
  fi
done <"$MANIFESTS"

if [[ -s "$DELEGATES_SEL" ]]; then stage_delegates "$DELEGATES_SEL"; fi

# ----------------------------------------------------------------- scans

SCANNED=0

run_gate() { # <label> <root> <baseline file or ""> [gate args...]
  local label="$1" root="$2" baseline="$3" status=0 out="$WORK/gate.out" err="$WORK/gate.err"
  shift 3
  command -v docker >/dev/null 2>&1 || die "docker is needed to run the scanner"
  local -a args=(gate .)
  local -a mounts=(--volume "$root:/scan:ro")
  if [[ -n "$baseline" ]]; then
    mounts+=(--volume "$ROOT/$baseline:/baseline.yaml:ro")
    args+=(--baseline /baseline.yaml)
  fi
  docker run --rm --network none "${mounts[@]}" "$SCANNER_IMAGE" "${args[@]}" "$@" >"$out" 2>"$err" || status=$?
  echo "== $label"
  cat "$out"
  # A rule that suppressed nothing is only worth saying when the baseline was matched
  # against everything it covers; here it covers more than what was staged.
  grep -v '^warning: baseline rule suppressed nothing' "$err" >&2 || true
  case "$status" in
    0) ;;
    1) fail "$label: SkillSpector reports active findings" ;;
    *) die "$label: the scan did not complete (exit $status)" ;;
  esac
  SCANNED=$((SCANNED + 1))
}

if [[ -n "$(find "$STAGE" -mindepth 1 -print -quit)" ]]; then
  extra=()
  if [[ -s "$STAGE_INCLUDES" ]]; then
    while IFS= read -r d; do extra+=(--include "$d"); done < <(sort -u "$STAGE_INCLUDES")
  fi
  baseline_arg=""
  if [[ -f "$INCLUDED_BASELINE" ]]; then baseline_arg="$INCLUDED_BASELINE"; fi
  run_gate "included skills" "$STAGE" "$baseline_arg" ${extra[@]+"${extra[@]}"}
fi

if [[ -s "$INREPO" ]]; then
  while IFS= read -r rel; do
    mkdir -p "$INSTAGE/$(dirname "$rel")"
    cp -RP "$rel" "$INSTAGE/$rel"
  done < <(sort -u "$INREPO")
  baseline_arg=""
  if [[ -f "$BASELINE" ]]; then baseline_arg="$BASELINE"; fi
  run_gate "in-repo skills" "$INSTAGE" "$baseline_arg"
fi

# --------------------------------------------------------------- verdict

mode="incremental"
if [[ "$RESCAN_ALL" == 1 ]]; then mode="full ($RESCAN_REASONS)"; fi
echo "included-skills: $SUMMARY_MANIFESTS manifest(s), $NINCLUDES git include(s), $NDELEGATES remote delegate(s), $SCANNED scan(s) run, $mode."
if [[ "$FAILS" -gt 0 ]]; then
  echo "included-skills: $FAILS failure(s)."
  exit 1
fi
echo "included-skills: ok"
