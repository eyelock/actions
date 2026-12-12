#!/usr/bin/env bash
# Tests for formula-version-strip. Needs git; the brew checks need Homebrew
# and are skipped, loudly, with SKIP_BREW=1. ONLINE=1 adds --online to the audit.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
action="$(dirname "$here")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

for name in ynh ynr; do
  cp "$here/fixtures/$name.rb" "$work/$name.rb"
  grep -q '^  version "' "$work/$name.rb" || fail "$name fixture has no version line to strip"
  bash "$action/strip.sh" "$work/$name.rb" 2>/dev/null
  ! grep -q '^  version "' "$work/$name.rb" || fail "$name: version line still there"
  diff <(grep -v '^  version "' "$here/fixtures/$name.rb") "$work/$name.rb" >/dev/null \
    || fail "$name: something other than the version line changed"
done
echo "ok: version line stripped, nothing else changed"

cp "$here/fixtures/no-version.rb" "$work/none.rb"
bash "$action/strip.sh" "$work/none.rb" 2>/dev/null
cmp -s "$here/fixtures/no-version.rb" "$work/none.rb" || fail "a formula without the line was changed"
echo "ok: formula without the line left unchanged"

# Only the two-space top-level line goes.
printf 'class A < Formula\n  version "1"\n  resource "x" do\n    version "2"\n  end\nend\n' > "$work/nested.rb"
bash "$action/strip.sh" "$work/nested.rb" 2>/dev/null
grep -q '^    version "2"' "$work/nested.rb" || fail "a nested version line was removed"
echo "ok: nested version line kept"

# Commit to a local bare tap, with a token that must not appear in output.
git init --quiet --bare --initial-branch=main "$work/srv/tap.git"
git clone --quiet "$work/srv/tap.git" "$work/seed" 2>/dev/null
git -C "$work/seed" -c user.name=t -c user.email=t@t commit --quiet --allow-empty -m seed
git -C "$work/seed" push --quiet origin HEAD:main
secret="s3cret-token-value"
out="$work/out.log"
TAP_TOKEN="$secret" TAP_SERVER_URL="file://$work/srv" \
  bash "$action/commit.sh" "$work/ynr.rb" tap Formula "ynr: update formula" >"$out" 2>&1 || { cat "$out" >&2; fail "commit failed"; }
! grep -q "$secret" "$out" || fail "the token appeared in the output"
! grep -q "$(printf 'x-access-token:%s' "$secret" | base64)" "$out" || fail "the encoded token appeared in the output"
git -C "$work/srv/tap.git" show main:Formula/ynr.rb | cmp -s - "$work/ynr.rb" || fail "tap does not hold the stripped formula"
echo "ok: committed to the tap, token not logged"
before="$(git -C "$work/srv/tap.git" rev-parse main)"
TAP_TOKEN="$secret" TAP_SERVER_URL="file://$work/srv" bash "$action/commit.sh" "$work/ynr.rb" tap Formula "again" >/dev/null 2>&1
[[ "$before" == "$(git -C "$work/srv/tap.git" rev-parse main)" ]] || fail "an unchanged formula made a new commit"
if TAP_TOKEN="" bash "$action/commit.sh" "$work/ynr.rb" tap Formula m >/dev/null 2>&1; then fail "an empty token was accepted"; fi
echo "ok: unchanged formula makes no commit; empty token refused"

if [[ "${SKIP_BREW:-}" == "1" ]]; then echo "SKIP: brew style and audit (SKIP_BREW=1)"; exit 0; fi
command -v brew >/dev/null || fail "brew not found (set SKIP_BREW=1 to skip the brew checks)"

tap="eyelock-test/formula-version-strip-$$"
brew tap-new --no-git "$tap" >/dev/null
brew trust "$tap" >/dev/null 2>&1 || true # newer brews refuse an untrusted tap
tapdir="$(brew --repository "$tap")"
trap 'brew untap "$tap" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT
for name in ynh ynr; do
  # The unstripped form is what GoReleaser wrote: prove the audit would fail on it.
  cp "$here/fixtures/$name.rb" "$tapdir/Formula/$name.rb"
  brew audit --strict "$tap/$name" >"$work/before.log" 2>&1 || true
  grep -q 'redundant with version scanned from URL' "$work/before.log" \
    || { cat "$work/before.log" >&2; fail "$name: audit did not flag the version line before the strip, so the test shows nothing"; }
  cp "$work/$name.rb" "$tapdir/Formula/$name.rb"
  brew style "$tap/$name" || fail "$name: brew style"
  brew audit --strict ${ONLINE:+--online} "$tap/$name" || fail "$name: brew audit --strict"
done
echo "ok: brew style and brew audit --strict clean on the stripped formulae"
