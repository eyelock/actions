# formula-version-strip

GoReleaser's `brews:` template always writes a `version "…"` line, which `brew audit --strict`
rejects as redundant with the URL. This action deletes that line from the rendered formula and
commits it to the tap. Set `skip_upload: true` in `brews:` so GoReleaser does not push its own copy.

```yaml
- uses: eyelock/actions/formula-version-strip@formula-version-strip-v1
  with:
    formula: dist/homebrew/Formula/ynh.rb
    tap-token: ${{ secrets.TAP_TOKEN }}
```

| Input | Default | |
|---|---|---|
| `formula` | required | Rendered formula path. |
| `tap-token` | required | Write access to the tap. Pass a secret (`secrets.*`, or an app-token action's output): GitHub masks the raw token only when it is a registered secret, and this action does not register it. The action registers the base64 header it derives from it, with `::add-mask::`, and hands the token to git through its environment, never in a URL or argument. |
| `tap-repository` | `eyelock/homebrew-tap` | |
| `formula-dir` | `Formula` | Directory in the tap. |
| `commit-message` | `<name>: update formula` | |
| `commit` | `true` | `false` strips only. |

Only lines matching `^  version "` (two spaces of indent) are removed, so a `version` inside a
nested block is kept. A formula without the line is left unchanged.

The tests (`tests/run.sh`) run the strip on GoReleaser-rendered formulae for ynh and ynr
(`tests/fixtures/`, from `goreleaser --snapshot`), then `brew style` and `brew audit --strict` on
the result in a throwaway tap, and check the commit against a local bare repository. The fixtures
carry the `bin/"name"` form in their `test` block that ynh, ynf and ynr now write themselves; the
strip does not touch it.

If another tool's release commits to the tap between this action's clone and its push, the push is
rejected; the action then fetches, rebases its one commit and pushes again, up to three tries.
