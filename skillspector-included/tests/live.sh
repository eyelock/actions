#!/usr/bin/env bash
# Live run (LIVE=1 tests/run.sh): the real ynd and the pinned scanner image, with the
# network. A third-party skill at a pinned commit is assembled by ynd preview and
# scanned as it comes out; the findings it has are accepted by a rule in the
# included-skills baseline at the path it is staged under.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$(dirname "$here")/included-skills.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export YNH_HOME="$work/ynh-home"

url="https://github.com/ollygarden/opentelemetry-agent-skills"
sha="70cd499c8684f7cb7b7149eee17e8ef119d602aa"

repo="$work/repo"
mkdir -p "$repo/.agents/harness"
git -C "$repo" init -q -b main
cat >"$repo/.agents/harness/plugin.json" <<JSON
{
  "name": "live",
  "version": "0.1.0",
  "includes": [{ "git": "$url", "ref": "$sha", "instructions": false, "pick": ["skills/otel-go"] }]
}
JSON
# shellcheck disable=SC2016 # the backticks are Markdown
printf '# Pinned\n\n## otel-go\n\n- **Source:** `%s` at `%s`\n' "$url" "$sha" >"$repo/.agents/harness/pinned-skills.md"

status=0
out="$(cd "$repo" && bash "$script" 2>&1)" || status=$?
echo "$out"
[[ "$status" == 1 ]] || { echo "LIVE FAIL: the unbaselined skill should be reported (exit 1), got $status" >&2; exit 1; }
grep -q "ollygarden/opentelemetry-agent-skills/70cd499c8684/otel-go/references/performance.md" <<<"$out" \
  || { echo "LIVE FAIL: the finding is not named by its staged path" >&2; exit 1; }

cat >"$repo/.skillspector-included-baseline.yaml" <<'YAML'
version: 2
rules:
  - id: "EA4"
    path: "ollygarden/opentelemetry-agent-skills/70cd499c8684/otel-go/references/performance.md"
    reason: "Advice to bound memory, not code that consumes it (ynw pinned-skills.md)."
YAML
(cd "$repo" && bash "$script") || { echo "LIVE FAIL: the baselined skill should pass" >&2; exit 1; }
echo "ok: live: ynd preview folder scanned by the pinned image; a baseline rule at the staged path accepts it"

# A local skill of the same name does not skip the scan: the real ynd merges the two (the
# local SKILL.md wins, the included skill's references still ship), and what it delivers
# is scanned under the included source.
mkdir -p "$repo/skills/otel-go"
printf -- '---\nname: otel-go\ndescription: a local skill of the same name\n---\n# local\n' >"$repo/skills/otel-go/SKILL.md"
rm "$repo/.skillspector-included-baseline.yaml"
status=0
out="$(cd "$repo" && bash "$script" 2>&1)" || status=$?
echo "$out"
[[ "$status" == 1 ]] || { echo "LIVE FAIL: an overridden included skill should still be scanned and reported (exit 1), got $status" >&2; exit 1; }
grep -q "ollygarden/opentelemetry-agent-skills/70cd499c8684/otel-go/references/performance.md" <<<"$out" \
  || { echo "LIVE FAIL: the included file that ships beside the local skill was not scanned" >&2; exit 1; }
echo "ok: live: a local skill of the same name does not skip the scan of the included one"

# The sensor set, included by git from eyelock/actions like any consumer would: ynd resolves
# the include and finds the sensor in it, and ynh check runs the sensor from the cache. The
# set brings sensors and no skills, so it passes with nothing to scan. SET_REF is a full commit
# of eyelock/actions that is on GitHub (CI gives it the pull request's head); it defaults to this
# checkout's HEAD, which only works once that commit is pushed.
set_ref="${SET_REF:-$(git -C "$here" rev-parse HEAD)}"
[[ "$set_ref" =~ ^[0-9a-f]{40}$ ]] || { echo "LIVE FAIL: SET_REF is not a full commit SHA: $set_ref" >&2; exit 1; }
consumer="$work/consumer"
mkdir -p "$consumer/.agents/harness"
git -C "$consumer" init -q -b main
cat >"$consumer/.agents/harness/plugin.json" <<JSON
{
  "name": "consumer",
  "version": "0.1.0",
  "includes": [{ "git": "https://github.com/eyelock/actions", "ref": "$set_ref", "path": "skillspector-included" }]
}
JSON
# shellcheck disable=SC2016 # the backticks are Markdown
printf '# Pinned\n\n## skillspector-included\n\n- **Source:** `https://github.com/eyelock/actions` at `%s`\n' "$set_ref" >"$consumer/.agents/harness/pinned-skills.md"
compose="$(ynd compose "$consumer" --format json)" || { echo "LIVE FAIL: ynd cannot resolve the sensor set included by git at $set_ref" >&2; exit 1; }
jq -e '(.includes[0].resolved == true) and (.sensors["skillspector-included"].origin == "include https://github.com/eyelock/actions")' <<<"$compose" >/dev/null \
  || { echo "LIVE FAIL: the included sensor set did not resolve or did not bring its sensor: $compose" >&2; exit 1; }
# the folder's own commands are not trust-checked, a remote include's are: accept them as a consumer does
ynh trust accept "$consumer" >/dev/null
status=0
out="$(cd "$consumer" && ynh check . --only skillspector-included 2>&1)" || status=$?
echo "$out"
[[ "$status" == 0 ]] || { echo "LIVE FAIL: ynh check of the included sensor set exited $status" >&2; exit 1; }
grep -q "skillspector-included.*pass" <<<"$out" || { echo "LIVE FAIL: ynh check did not report the sensor as passing" >&2; exit 1; }
# and it is the real script that ran: an include with no ledger entry beside it makes the same check fail
cat >"$consumer/.agents/harness/plugin.json" <<JSON
{
  "name": "consumer",
  "version": "0.1.0",
  "includes": [
    { "git": "https://github.com/eyelock/actions", "ref": "$set_ref", "path": "skillspector-included" },
    { "git": "$url", "ref": "$sha", "instructions": false, "pick": ["skills/otel-go"] }
  ]
}
JSON
ynd compose "$consumer" --format json >/dev/null  # fills the include cache, which trust reads
ynh trust accept "$consumer" >/dev/null
status=0
out="$(cd "$consumer" && ynh check . --only skillspector-included 2>&1)" || status=$?
echo "$out"
[[ "$status" != 0 ]] || { echo "LIVE FAIL: ynh check passed a harness with an include the ledger does not name" >&2; exit 1; }
echo "ok: live: the sensor set included by git from eyelock/actions resolves, runs under ynh check, passes a clean harness and fails an unrecorded include"
