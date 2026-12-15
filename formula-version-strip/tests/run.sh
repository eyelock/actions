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
env -u GITHUB_ACTIONS TAP_TOKEN="$secret" TAP_SERVER_URL="file://$work/srv" \
  bash "$action/commit.sh" "$work/ynr.rb" tap Formula "ynr: update formula" >"$out" 2>&1 || { cat "$out" >&2; fail "commit failed"; }
! grep -q "$secret" "$out" || fail "the token appeared in the output"
! grep -q "$(printf 'x-access-token:%s' "$secret" | base64)" "$out" || fail "the encoded token appeared in the output"
git -C "$work/srv/tap.git" show main:Formula/ynr.rb | cmp -s - "$work/ynr.rb" || fail "tap does not hold the stripped formula"
echo "ok: committed to the tap, token not logged"
before="$(git -C "$work/srv/tap.git" rev-parse main)"
env -u GITHUB_ACTIONS TAP_TOKEN="$secret" TAP_SERVER_URL="file://$work/srv" bash "$action/commit.sh" "$work/ynr.rb" tap Formula "again" >/dev/null 2>&1
[[ "$before" == "$(git -C "$work/srv/tap.git" rev-parse main)" ]] || fail "an unchanged formula made a new commit"
if TAP_TOKEN="" bash "$action/commit.sh" "$work/ynr.rb" tap Formula m >/dev/null 2>&1; then fail "an empty token was accepted"; fi
echo "ok: unchanged formula makes no commit; empty token refused"

# In a workflow run the derived header is registered with ::add-mask:: (exactly once),
# and the raw token still never appears.
b64="$(printf 'x-access-token:%s' "$secret" | base64)"
GITHUB_ACTIONS=true TAP_TOKEN="$secret" TAP_SERVER_URL="file://$work/srv" \
  bash "$action/commit.sh" "$work/ynr.rb" tap Formula "again" >"$out" 2>&1
[[ "$(grep -c -F "$b64" "$out")" == "1" ]] || fail "the encoded token was not printed exactly once"
grep -qxF "::add-mask::$b64" "$out" || fail "the encoded token was printed other than in add-mask"
! grep -q "$secret" "$out" || fail "the token appeared in the output"
echo "ok: derived header registered with add-mask once, token not logged"

# A push that loses a race (another tool commits to the tap between clone and push) is retried.
mkdir -p "$work/tmpl/hooks"
cat > "$work/tmpl/hooks/pre-push" <<HOOK
#!/usr/bin/env bash
[[ -e "$work/raced" ]] && exit 0
touch "$work/raced"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
git clone --quiet "$work/srv/tap.git" "$work/other" 2>/dev/null
echo other > "$work/other/other.rb"
git -C "$work/other" add other.rb
git -C "$work/other" -c user.name=o -c user.email=o@o commit --quiet -m other
git -C "$work/other" push --quiet origin HEAD:main
HOOK
chmod +x "$work/tmpl/hooks/pre-push"
cp "$here/fixtures/ynh.rb" "$work/raced.rb"
env -u GITHUB_ACTIONS GIT_TEMPLATE_DIR="$work/tmpl" TAP_TOKEN="$secret" TAP_SERVER_URL="file://$work/srv" \
  bash "$action/commit.sh" "$work/raced.rb" tap Formula "raced: update formula" >"$out" 2>&1 || { cat "$out" >&2; fail "commit did not survive a concurrent push"; }
[[ -e "$work/raced" ]] || fail "the race was not simulated"
git -C "$work/srv/tap.git" show main:Formula/raced.rb >/dev/null || fail "tap lost our commit after the race"
git -C "$work/srv/tap.git" show main:other.rb >/dev/null || fail "tap lost the other tool's commit"
echo "ok: a push that loses a race is rebased and retried"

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
