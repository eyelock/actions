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
