// Count the complete eager startup graph, including App after WASM initialization.
import fs from "node:fs";
import path from "node:path";
import { verifyBundleBudget } from "../src/clientCore.ts";

// 1151 (was 1150, master sat 21 bytes under it): +0.6 kB for the persistence guard that keeps
// optimistic rows out of the sidebar cache (docs/specs/client-persistence.md, #2362).
// 1153 (master sat at 1151): +1.1 kB for the transcript keeping a failed turn's account action
// (docs/spec-cards/account-verification-action.md, #2382); its buttons and URL load lazily.
// 1154 (master sat at 1153): +0.4 kB for a send that waits out a Core restart with the same key
// and never shows a proxy page (docs/operations/deploy-safe-sends.md, #2407).
// 1156 (master sat at 1154): +1.8 kB for renewing the Core session on a 401 instead of signing
// out, and keeping URL and username when it expires (docs/specs/session-refresh.md, #2394);
// the renewal itself, its timer and token parsing load lazily (sessionRenewal.ts).
// 1157 (master sat at 1156): +0.3 kB for locald upstream_unreachable reason + origin diagnostics (#2433).
// 1158 (master sat at 1157, 211 B over): +0.5 kB for authoritative rename reconciliation (#2452) and
// in-place settlement of managed_machine_expired -> managed_machine_expiry_cleaned transcript notices.
// 1159 (master sat at 1158): +0.3 kB for WPE Select mousedown/blur fix (#2489), inline local-sync pill (#2494),
// and silent refresh on remote_goal_resume_conflict (#2497).
// 1160 (master sat at 1159): +0.3 kB for opening file links whose names are accented,
// percent-encoded, carry a heading or have no extension.
const BUDGET_KB = 1160;
const BUDGET_BYTES = BUDGET_KB * 1024;
const LAZY = ["katex", "mermaid", "pdfjs-dist", "cytoscape"];
const dist = path.resolve(process.argv[2] ?? "dist");
const manifest = JSON.parse(fs.readFileSync(path.join(dist, ".vite/manifest.json"), "utf8"));
const seen = new Set();
const visit = key => {
  if (seen.has(key)) return;
  const entry = manifest[key];
  if (!entry) throw new Error(`Missing startup manifest entry: ${key}`);
  seen.add(key);
  for (const dependency of entry.imports ?? []) visit(dependency);
};
const roots = Object.keys(manifest).filter(key => manifest[key].isEntry);
if (!roots.length) throw new Error("Missing startup entry in Vite manifest");
for (const key of roots) {
  visit(key);
  // The tiny bootstrap immediately imports index; include that first boundary.
  for (const dependency of manifest[key].dynamicImports ?? []) visit(dependency);
}
// Vite can coalesce the App into a shared dynamic chunk, keyed by _appEntry-HASH.js
// rather than its source path. Require one named App entry and count its imports.
const apps = Object.keys(manifest).filter(key => manifest[key].name === "appEntry" && manifest[key].isDynamicEntry);
if (apps.length !== 1) throw new Error("Missing or ambiguous eager App entry in Vite manifest");
visit(apps[0]);
let bytes = 0;
const offenders = [], files = new Set([...seen].map(key => manifest[key].file));
// HTML transforms can inject scripts outside Vite's manifest. Reject anything
// outside the counted graph rather than silently exempting its bytes/imports.
const html = fs.readFileSync(path.join(dist, "index.html"), "utf8");
const baseURL = new URL("https://orb-bundle.invalid/");
for (const tag of html.matchAll(/<script\b[^>]*>/gi)) {
  const src = /\ssrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(tag[0]);
  if (!src) continue;
  const value = (src[1] ?? src[2] ?? src[3]).trim();
  const url = new URL(value, baseURL);
  const file = decodeURIComponent(url.pathname).replace(/^\//, "");
  if (/^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(value) || value.includes("\\") ||
      url.origin !== baseURL.origin || !files.has(file)) throw new Error(`Unaccounted startup script: ${value}`);
}
for (const file of files) {
  const code = fs.readFileSync(path.join(dist, file), "utf8");
  bytes += Buffer.byteLength(code);
  const name = path.basename(file);
  if (/\bkatex-display\b/.test(code) && /renderToString/.test(code) && /KaTeX parse error/.test(code)) offenders.push(`${file}: katex`);
  if (/mermaid/i.test(name) || LAZY.some(lazy => name.startsWith(lazy))) offenders.push(file);
}
const kb = Math.ceil(bytes / 1024);
console.log(`startup JS: ${kb} kB in ${files.size} chunks (budget ${BUDGET_KB} kB)`);
const admitted = verifyBundleBudget(bytes, BUDGET_BYTES, apps.length === 1, offenders.length > 0);
if (offenders.length) { console.error(`lazy dependencies in the startup bundle: ${offenders.join(", ")}`); process.exit(1); }
if (!admitted) { console.error(`startup JS over budget by ${bytes - BUDGET_BYTES} bytes (${Math.max(1, kb - BUDGET_KB)} kB)`); process.exit(1); }
