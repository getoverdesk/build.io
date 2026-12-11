// Writes latest.json, the update manifest every installed app reads, with the
// application's own manifest builder (scripts/release-manifest.ts of the source,
// the one its release workflow uses), but with the public download URLs the
// packages will have once published:
//   https://github.com/<public repo>/releases/download/<tag>/<file>
//
//   node latest-json.mjs <source dir> <packages dir> <version> <base URL> <notes file> <out file>
//
// Fails, writing nothing, when a package, a signature or the .dmg is missing.
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const [src, dist, version, base, notesFile, out] = process.argv.slice(2);
if (!src || !dist || !version || !base || !notesFile || !out) {
  console.error('usage: node latest-json.mjs <source dir> <packages dir> <version> <base URL> <notes file> <out file>');
  process.exit(2);
}

async function main() {
  const { buildManifest, signedPackages } = await import(pathToFileURL(resolve(src, 'scripts/release-manifest.ts')).href);

  const assets = readdirSync(dist)
    .filter((name) => /^[A-Za-z0-9._-]+$/.test(name))
    .map((name) => ({ name, url: `${base}/${name}` }));
  const signatures = {};
  for (const name of signedPackages(assets)) {
    try {
      signatures[name] = readFileSync(join(dist, `${name}.sig`), 'utf8');
    } catch {
      // buildManifest names the missing signature.
    }
  }
  const manifest = buildManifest({
    version,
    notes: readFileSync(notesFile, 'utf8').trim(),
    pubDate: new Date().toISOString(),
    assets,
    signatures,
  });
  writeFileSync(out, JSON.stringify(manifest, null, 2) + '\n');
  console.log(`${out}: ${Object.keys(manifest.platforms).join(', ')}`);
}

// Only the message of an error is printed: a stack trace would quote source lines (public log).
main().catch((e) => {
  console.error(e instanceof Error ? e.message : String(e));
  process.exit(1);
});
