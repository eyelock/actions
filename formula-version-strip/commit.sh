#!/usr/bin/env bash
# Commit a formula to the tap's default branch.
#
# The token comes only from the TAP_TOKEN environment variable. It is handed
# to git through git's environment config, never on a command line or in a
# URL, so it cannot reach the log or the clone's .git/config. It is never
# echoed, not even in an add-mask command (GitHub masks a secret itself).
#
#
# Usage: TAP_TOKEN=... commit.sh <formula.rb> <tap-repository> <formula-dir> <message>
# Environment: TAP_SERVER_URL (default https://github.com)
set -euo pipefail

if [[ "${1:-}" == "--help" ]]; then
  echo "usage: TAP_TOKEN=... commit.sh <formula.rb> <tap-repository> <formula-dir> <message>" >&2
  exit 0
fi
if [[ $# -ne 4 ]]; then
  echo "commit.sh: expected formula, tap repository, formula directory and message" >&2
  exit 2
fi
if [[ -z "${TAP_TOKEN:-}" ]]; then
  echo "commit.sh: no tap token given" >&2
  exit 2
fi

formula="$1" tap="$2" dir="$3" message="$4"
server="${TAP_SERVER_URL:-https://github.com}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

basic="$(printf 'x-access-token:%s' "$TAP_TOKEN" | base64 | tr -d '\n')"
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0="http.extraheader"
export GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $basic"
export GIT_TERMINAL_PROMPT=0

git clone --quiet --depth=1 "$server/$tap.git" "$work/tap"
mkdir -p "$work/tap/$dir"
cp "$formula" "$work/tap/$dir/$(basename "$formula")"
cd "$work/tap"
git add -- "$dir/$(basename "$formula")"
if git diff --cached --quiet; then
  echo "the tap already holds this formula; nothing to commit" >&2
  exit 0
fi
git -c user.name="github-actions[bot]" \
    -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit --quiet --message "$message"
git push --quiet origin HEAD
echo "committed $dir/$(basename "$formula") to $tap" >&2
