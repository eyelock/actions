# actions

Reusable GitHub Actions. Each one lives in its own directory and is versioned and released on
its own, so upgrading one never forces an upgrade of another.

| Action | Use | Image |
|---|---|---|
| [skillspector](skillspector/) | `eyelock/actions/skillspector@skillspector-v1` | `ghcr.io/eyelock/skillspector:1` |
| [formula-version-strip](formula-version-strip/) | `eyelock/actions/formula-version-strip@formula-version-strip-v1` | none |
| [skillspector-included](skillspector-included/) | a ynh sensor set, not a workflow action: a harness includes it by git at the full commit SHA of `skillspector-included-v1` (or `-v1.0.0`) | none |

## Versions

An action's releases are tagged `<action>-v<version>`, and `<action>-v<major>` moves to the
latest release of that major version. Actions that ship a container publish it as
`ghcr.io/eyelock/<action>` with the same version and major tags, so the image also works
outside GitHub Actions.

Pin the major tag to receive fixes, or an exact version (or commit SHA) to upgrade only when
you choose. A ref that is not a release tag builds the action's image from source.

A ynh sensor set is released the same way (`skillspector-included-v1.0.0`, with
`skillspector-included-v1` moved to the latest 1.x), but a harness pins an include by the full commit SHA
the tag points at, not by the tag; see [skillspector-included](skillspector-included/#use).

## Contributing

Each change carries a changeset naming the action it changes (`pnpm changeset`). See
[AGENTS.md](AGENTS.md) for the layout and conventions.
