#!/usr/bin/env node
// Keep a sensor set's .agents/harness/plugin.json `version` equal to its package.json
// version. changesets bumps only package.json, so this runs after `changeset version`.
// The package version is the release's version; plugin.json only repeats it.
//
// Usage: node scripts/sync-plugin-version.mjs [--help]

import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

if (process.argv.includes("--help")) {
  console.error("usage: node scripts/sync-plugin-version.mjs\nCopies each package version to its .agents/harness/plugin.json.");
  process.exit(0);
}

const root = new URL("..", import.meta.url).pathname;
const workspace = readFileSync(join(root, "pnpm-workspace.yaml"), "utf8");
const dirs = [...workspace.matchAll(/^\s*-\s*"?([^"\n]+)"?\s*$/gm)].map((m) => m[1]);

for (const dir of dirs) {
  const plugin = join(root, dir, ".agents/harness/plugin.json");
  if (!existsSync(plugin)) continue;
  const { version } = JSON.parse(readFileSync(join(root, dir, "package.json"), "utf8"));
  const manifest = JSON.parse(readFileSync(plugin, "utf8"));
  if (manifest.version === version) continue;
  manifest.version = version;
  writeFileSync(plugin, `${JSON.stringify(manifest, null, 2)}\n`);
  console.error(`${dir}: plugin.json version is now ${version}`);
}
