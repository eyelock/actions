# skillspector

## 1.1.1

### Patch Changes

- [#10](https://github.com/eyelock/actions/pull/10) [`863ce06`](https://github.com/eyelock/actions/commit/863ce06136c5057ea9ff421fa9fad856c6ad86ce) Thanks [@dependabot](https://github.com/apps/dependabot)! - deps: Bump python from `34386ef` to `44cf179` in /skillspector

- [#26](https://github.com/eyelock/actions/pull/26) [`5dddf84`](https://github.com/eyelock/actions/commit/5dddf8425c45f0d67c88dfde9fd4432a4fb2ae1d) Thanks [@eyelock](https://github.com/eyelock)! - README: the ynh sensor example used a `security` category, which is not in the sensor schema. It is `behaviour`.

## 1.1.0

### Minor Changes

- New `include` input: directories without a `SKILL.md` (agents, rules, commands, `.claude`) are scanned as one unit each, so harness artifacts other than skills are gated too. A file in both an included directory and a skill is reported once.
