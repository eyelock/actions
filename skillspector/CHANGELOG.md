# skillspector

## 1.2.0

### Minor Changes

- [#32](https://github.com/eyelock/actions/pull/32) [`a84ea8a`](https://github.com/eyelock/actions/commit/a84ea8acf8529beed9f5867cb8fd6bd5a3ae4acc) Thanks [@eyelock-actions-bot](https://github.com/apps/eyelock-actions-bot)! - SkillSpector v2.14.0 (was v2.13.0). New rules can report findings that v2.13.0 did not.

### Patch Changes

- [#10](https://github.com/eyelock/actions/pull/10) [`863ce06`](https://github.com/eyelock/actions/commit/863ce06136c5057ea9ff421fa9fad856c6ad86ce) Thanks [@dependabot](https://github.com/apps/dependabot)! - deps: Bump python from `34386ef` to `44cf179` in /skillspector

- [#26](https://github.com/eyelock/actions/pull/26) [`5dddf84`](https://github.com/eyelock/actions/commit/5dddf8425c45f0d67c88dfde9fd4432a4fb2ae1d) Thanks [@eyelock](https://github.com/eyelock)! - README: the ynh sensor example used a `security` category, which is not in the sensor schema. It is `behaviour`.

## 1.1.0

### Minor Changes

- New `include` input: directories without a `SKILL.md` (agents, rules, commands, `.claude`) are scanned as one unit each, so harness artifacts other than skills are gated too. A file in both an included directory and a skill is reported once.
