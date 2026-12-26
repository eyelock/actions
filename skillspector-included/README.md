# skillspector-included

A [ynh](https://github.com/eyelock/ynh) sensor set that gates what a harness brings in from other
repositories. One blocking command sensor, `skillspector-included`, checks every git include of every
harness manifest in the tree it measures, and holds every remote `delegates_to` entry to the same rules:

1. **Pinned.** A remote include's `ref` is a full 40-hex commit SHA, not a branch, a tag or a short SHA.
2. **Recorded.** A ledger entry names the include's URL and the same SHA.
3. **Scanned.** The skills it brings in, as assembled, are clean under
   [SkillSpector](../skillspector/) at an exact pinned version.

Rules 1 and 2 are cheap and run on every include every time. Rule 3 runs only on what a change adds or
re-pins (below).

## Use

The sensor set is released like the actions here: `skillspector-included-v1.0.0` is a release, and
`skillspector-included-v1` moves to the latest 1.x. A harness pins an include by the full commit SHA, so the
tag is how you choose a release and the SHA it points at is what you pin and record in the ledger like any
other include:

```bash
git ls-remote https://github.com/eyelock/actions 'refs/tags/skillspector-included-v1.0.0^{}'  # an exact release
git ls-remote https://github.com/eyelock/actions 'refs/tags/skillspector-included-v1^{}'       # the latest 1.x
```

```json
"includes": [
  {
    "git": "https://github.com/eyelock/actions",
    "ref": "<full commit SHA>",
    "path": "skillspector-included"
  }
]
```

`ynh check <harness> --only skillspector-included` then runs it. A consumer may soften `tolerance`; the
command is the publisher's. It needs `bash`, `git` and `jq`, and `ynd` (it ships with ynh) and `docker`
when a scan is due. A harness needs its includes in the ynh cache, which `ynd preview` fills.

In CI, give it the pull request's base so it can tell what changed:

```yaml
- uses: actions/checkout@v7
- run: git fetch --no-tags --depth=1 origin "$BASE_SHA"
  env:
    BASE_SHA: ${{ github.event.pull_request.base.sha }}
- run: ynh check . --only skillspector-included
  env:
    INCLUDED_SKILLS_BASE: ${{ github.event.pull_request.base.sha }}
```

With no base (a push, a local run) every include is scanned. A base that is not in the checkout is an
error, never a silent full or empty scan.

## What is scanned

| Include | Rule 1 and 2 | Scanned from | Scanned when |
|---|---|---|---|
| Remote git (`https://...`) | yes | `ynd preview`, as assembled | the change adds it or re-pins it; or everything is rescanned |
| In-repo (`.`, `../..`) | no ref to pin | the tree, at repository paths | the change touches its skills; or everything is rescanned |

**Remote includes.** The script runs `ynd compose --format json` to see which include each skill, agent,
rule and command comes from, and `ynd preview -v claude -o <dir>` to get each as the vendor receives it
(files an include ships but the harness never assembles are not scanned). They are staged as
`<org>/<repo>/<sha12>/<skill>/` (agents, rules and commands as `<org>/<repo>/<sha12>/_agents/<name>.md`,
and so on) and scanned with `docker run --network none ghcr.io/eyelock/skillspector:<version> gate .`.
A baseline rule binds to one commit because the commit is in the path:

```yaml
# .skillspector-included-baseline.yaml
version: 2
rules:
  - id: "EA4"
    path: "ollygarden/opentelemetry-agent-skills/70cd499c8684/otel-go/references/performance.md"
    reason: "Advice to bound memory, not code that consumes it."
```

**In-repo includes.** Their skills are copied from the tree to their repository paths and scanned against
`.skillspector-baseline.yaml`, whose paths are repository paths. The pull request is the pin.

**Overridden skills.** A local skill and an included one of the same name do not exclude each other:
`ynd preview` merges them (checked on ynd v0.18.2). The local file wins where both have one, and the
included skill's other files, its `references/` for one, still ship. So the delivered tree is what is staged,
under the included source, and scanned whole: when one source delivers the name, a local skill of the same
name never skips the scan. (That includes the local files of the merged tree, so a finding in either shows
under the included skill's path.)
An agent, rule or command of the same name is staged the same way, as the one file delivered. Two included
sources delivering one name are told apart by each include's declared source: `ynd compose` names no
commit for an artifact, so each selected source is assembled on its own (`ynd preview` of the harness
with only that include) and staged and scanned under its own source and commit. Each must be pinned,
recorded and clean, or the gate fails.

What is scanned differs there: the solo harness holds only that include, so a local skill of the same name is
not in what is staged, and its files, though delivered, are not scanned by this gate. (Before the two-source
path existed, the name failed closed.) This is safe because the local files are in the pull request itself,
reviewed like any other change to the repository, while the gate's job is to cover what the pull request
does not show: an include's content at its pin. The included files of each source are still scanned whole.

**An include that cannot be matched.** The script finds an include's skills by the source `ynd compose` names
for it (`org/repo`, with `/path` when the include has one). An added or re-pinned include to which compose
attributes no skill, agent, rule or command, such as one on a host without a two-segment `org/repo` or one
that is only sensors and hooks, **fails** and is named, with the sources compose did name. It is never a
silent `0 scan(s) run`. The sensor set itself (`eyelock/actions` at `skillspector-included`) brings sensors
and nothing to scan, so adding or re-pinning it passes. Any other include that really brings nothing is
listed in the policy file's `artifactless_includes`, which a reviewer sees in the diff and which rescans
everything when it changes.

An `artifactless_includes` entry is a waiver, and a reviewer has to accept it the way they accept a baseline
rule. It is matched by `org/repo[/path]`, not by SHA, so **it lasts across re-pins**: a later re-pin of that
include passes the "nothing attributed" check too, even if the new commit starts bringing skills. Any artifact
compose does attribute to a listed include is still staged and scanned; the waiver covers only an include whose
source compose names differently (a GitLab subgroup, say), and so cannot be matched. Accept an entry only for an
include that really brings sensors or hooks alone, and re-read the include whenever it is re-pinned.

## Delegates

A remote `delegates_to` entry (`git` a URL, with `ref` and `path`) brings a whole harness, skills included, from
another repository, so it is checked like an include:

1. **Pinned.** `ref` is a full 40-hex commit SHA, and `git` is an `https://` or `ssh://` URL (or `user@host:path`):
   a value that git could read as an option (led by a dash) or as a helper transport (`ext::`) fails rule 1 and is never fetched.
2. **Recorded.** A ledger entry (the manifest's own or a shared ledger) names the delegate's URL and the same SHA.
3. **Scanned.** The script fetches the delegate at that commit, assembles its harness at `path` with
   `ynd preview`, and scans what that delivers, staged as `<org>/<repo>/<sha12>/_delegate/<path>/<skill>/`
   (agents, rules and commands as `_agents`, `_rules` and `_commands` beside them), against the
   included-skills baseline. It runs when the change adds or re-pins the entry, changes it in any other way
   (a changed `model`, say), or when everything is rescanned. A delegate that delivers nothing to scan fails.

A delegate whose `git` is `.` or begins with `.` is in the repository: it has no ref to pin and the pull request
is the pin, as for an in-repo include. Fetching a delegate needs the network and `git`.

## What rescans everything

An include is not rescanned while nothing that could change the answer has changed. Everything is
rescanned when the change touches:

- the **scanner pin**, which travels with the sensor set's own pin in a harness's includes: taking a new
  release of this sensor set is a re-pin of the include named `eyelock/actions` at `skillspector-included`;
- either **baseline** (`.skillspector-baseline.yaml`, `.skillspector-included-baseline.yaml`);
- the **policy file** (`included-skills-policy.json`).

## The policy file

`included-skills-policy.json` at the root of the measured tree. Every key is optional, and a repository
with no file gets the defaults:

| Key | Default | |
|---|---|---|
| `base` | none | A ref to diff against when `--base` and `$INCLUDED_SKILLS_BASE` are not given. |
| `ledger` | `pinned-skills.md` | The ledger file name, looked for beside each manifest. |
| `shared_ledgers` | `[]` | Further ledgers any manifest may use, such as one desk ledger for first-party includes. |
| `baseline` | `.skillspector-baseline.yaml` | Accepted findings in in-repo skills. |
| `included_baseline` | `.skillspector-included-baseline.yaml` | Accepted findings in included skills. |
| `exclude` | `[]` | Manifest paths to skip, as shell globs. |
| `artifactless_includes` | `[]` | Includes (`org/repo[/path]`) that bring no skills, agents, rules or commands, so need no scan. Anything not listed (and not the sensor set) that ynd attributes nothing to fails. An entry is a waiver that lasts across re-pins (see above). |

A ledger entry is a paragraph of the ledger (text between blank lines) that holds both the include's URL
and the full SHA. The URL must not run into a longer repository name.

## Exit status

`0` passes. `1` means a rule failed or the scanner reported active findings. `2` means the check could
not be made: `ynd`, `docker` or `jq` is missing, a preview failed, or the scan did not complete. It is
never a pass.

## Upgrading the scanner

The script pins an exact image, `ghcr.io/eyelock/skillspector:<version>`, and `version_command` in
`.agents/harness/plugin.json` names the same one, so `ynh check` records the version that ran (the tests
fail if the two disagree). Bump both together in a reviewed pull request. A consumer takes the bump by
re-pinning this sensor set, which rescans everything.

## Development

```bash
bash skillspector-included/tests/run.sh          # stub ynd and docker: no network
LIVE=1 bash skillspector-included/tests/run.sh   # also the real ynd and the pinned image
```

The tests cover each rule, what is and is not rescanned, an include no compose source matches, an overridden
skill, and the release plan (`scripts/release-plan.mjs` lists this set as `skillspector-included-v<version>`
with no image). The live run assembles a third-party skill with `ynd preview`, scans it with the pinned image,
accepts its one finding by a baseline rule at the staged path, checks that a local skill of the same name does
not skip the scan, and includes this sensor set by git from `eyelock/actions` in a consumer harness, runs it
under `ynh check` and watches it pass a clean harness and fail an unrecorded include (`SET_REF`, a full
commit of `eyelock/actions` that is on GitHub, defaults to this checkout's `HEAD`).

## Releasing

The package version in `package.json` is the release's version, and a changeset bumps it like an action's.
`.agents/harness/plugin.json` repeats it, which changesets do not bump, so `pnpm changeset:version` copies it
over (`scripts/sync-plugin-version.mjs`), and the tests fail if the two differ. The first merge to `main`
tags `skillspector-included-v1.0.0` and moves `skillspector-included-v1`; no image is published.

## Not covered

- A delegate's own includes and delegates are followed only as far as `ynd preview` assembles them in the scan; each is pinned and ledgered by the delegate's own manifest, which this sensor checks when it runs there.
- Tags do not pin: a harness pins the full commit SHA a tag points at (rule 1 applies to this include too),
  so taking a new release is a re-pin, which rescans everything.
