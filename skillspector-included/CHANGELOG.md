# skillspector-included

## 1.1.0

### Minor Changes

- [#31](https://github.com/eyelock/actions/pull/31) [`838df49`](https://github.com/eyelock/actions/commit/838df49d13f07a5c96d7df92d021d8aae7a3f2ca) Thanks [@eyelock](https://github.com/eyelock)! - Pass a harness that includes one skill name from two distinct pinned sources: each source is assembled on its own by its declared source and scanned, and the gate fails when either is unpinned, unrecorded or not clean (it used to fail the name as ambiguous).

- [#30](https://github.com/eyelock/actions/pull/30) [`24f69f5`](https://github.com/eyelock/actions/commit/24f69f555c9d9efe31ddd4459eec52a61f7ed334) Thanks [@eyelock](https://github.com/eyelock)! - Check a harness's remote `delegates_to` entries like an include: pinned to a full commit SHA, recorded in the ledger, and scanned (fetched at the pinned commit and assembled with `ynd preview`).
