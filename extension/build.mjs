// Bundles the extension into dist/. The manifest's version comes from ../VERSION and its
// "key" from public-key.txt, which pins the extension ID the Mac app trusts.
// Usage: node build.mjs [--watch]

import { context } from "esbuild";
import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = path.dirname(fileURLToPath(import.meta.url));
const dist = path.join(root, "dist");
const watch = process.argv.includes("--watch");

const shared = {
  bundle: true,
  target: "chrome116",
  legalComments: "none",
  // Readable output: easier to review, and what store reviewers expect.
  minify: false,
  sourcemap: watch ? "inline" : false,
  logLevel: "info",
};

const builds = [
  { entryPoints: [path.join(root, "src/background/index.ts")], outfile: path.join(dist, "background.js"), format: "esm" },
  { entryPoints: [path.join(root, "src/content/overlay.ts")], outfile: path.join(dist, "content.js"), format: "iife" },
  { entryPoints: [path.join(root, "src/popup/popup.ts")], outfile: path.join(dist, "popup.js"), format: "iife" },
];

async function writeStatic() {
  await cp(path.join(root, "static"), dist, { recursive: true });
  const manifest = JSON.parse(await readFile(path.join(root, "static/manifest.json"), "utf8"));
  manifest.version = (await readFile(path.join(root, "../VERSION"), "utf8")).trim();
  manifest.key = (await readFile(path.join(root, "public-key.txt"), "utf8")).trim();
  await writeFile(path.join(dist, "manifest.json"), JSON.stringify(manifest, null, 2) + "\n");
}

await rm(dist, { recursive: true, force: true });
await mkdir(dist, { recursive: true });
await writeStatic();

const contexts = await Promise.all(builds.map((options) => context({ ...shared, ...options })));
if (watch) {
  await Promise.all(contexts.map((ctx) => ctx.watch()));
  console.log("Watching for changes. Static files are copied once; restart to pick up edits there.");
} else {
  await Promise.all(contexts.map((ctx) => ctx.rebuild()));
  await Promise.all(contexts.map((ctx) => ctx.dispose()));
  console.log(`Built ${dist}`);
}
