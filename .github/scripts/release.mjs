// The files of a release, checked and described without any code of the
// application: only Node's own modules. Used by build.yml.
//
//   node release.mjs names <version> <linux|windows|macos|packages|signed>
//       the exact file names, one per line (signed: the packages with an updater signature)
//   node release.mjs check <dir> <version> <linux|windows|macos|unsigned|signed>
//       <dir> holds exactly those files (signed: the packages and their .sig), nothing else
//   node release.mjs verify <dir> <version> <public key> <file>...
//       each <file>.sig is a minisign signature of <file> by <public key> (base64, as in
//       tauri.conf.json), and its trusted comment names <version>, as the app's updater checks
//   node release.mjs latest <dir> <version> <base URL> <notes file> <out>
//       latest.json, the update manifest, with <base URL>/<file> for each package: the same
//       keys, order and content as the source's scripts/release-manifest.ts
//
// Errors print a fixed message naming the file at fault, never a stack trace.
// The names, keys and defaults are those of release-manifest.ts and of the
// packages `tauri build` makes; scripts/lib/public-release.sh (source repository)
// holds the same list for the publisher.
import { createHash, createPublicKey, verify } from 'node:crypto';
import { readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

/** The packages of version `v`, by platform, and whether the updater installs it (signed). */
function packages(v) {
  return {
    linux: [
      { name: `Overdesk_${v}_amd64.AppImage`, signed: true },
      { name: `Overdesk_${v}_amd64.deb`, signed: true },
      { name: `Overdesk-${v}-1.x86_64.rpm`, signed: true },
    ],
    windows: [
      { name: `Overdesk_${v}_x64_en-US.msi`, signed: true },
      { name: `Overdesk_${v}_x64-setup.exe`, signed: true },
    ],
    macos: [
      { name: `Overdesk_${v}_universal.app.tar.gz`, signed: true },
      // For people installing by hand: the updater never reads it.
      { name: `Overdesk_${v}_universal.dmg`, signed: false },
    ],
  };
}

/** latest.json's keys, in release-manifest.ts's order, and the package each one points at. */
function manifestKeys(v) {
  const appimage = `Overdesk_${v}_amd64.AppImage`;
  const nsis = `Overdesk_${v}_x64-setup.exe`;
  const app = `Overdesk_${v}_universal.app.tar.gz`;
  return [
    ['linux-x86_64-appimage', appimage],
    ['linux-x86_64-deb', `Overdesk_${v}_amd64.deb`],
    ['linux-x86_64-rpm', `Overdesk-${v}-1.x86_64.rpm`],
    ['windows-x86_64-msi', `Overdesk_${v}_x64_en-US.msi`],
    ['windows-x86_64-nsis', nsis],
    // One universal build serves both Mac processors.
    ['darwin-aarch64-app', app],
    ['darwin-x86_64-app', app],
    // The keys an updater without an install type looks for.
    ['linux-x86_64', appimage],
    ['windows-x86_64', nsis],
    ['darwin-aarch64', app],
    ['darwin-x86_64', app],
  ];
}

function names(v, set) {
  const p = packages(v);
  const all = [...p.linux, ...p.windows, ...p.macos];
  switch (set) {
    case 'linux':
    case 'windows':
    case 'macos':
      return p[set].map((x) => x.name);
    case 'packages':
    case 'unsigned':
      return all.map((x) => x.name);
    case 'signed':
      return all.filter((x) => x.signed).map((x) => x.name);
    default:
      throw new Error(`unknown set ${set}`);
  }
}

function check(dir, v, set) {
  const want = set === 'signed' ? [...names(v, 'packages'), ...names(v, 'signed').map((n) => `${n}.sig`)] : names(v, set);
  const have = readdirSync(dir);
  const missing = want.filter((n) => !have.includes(n));
  const extra = have.filter((n) => !want.includes(n));
  for (const n of have) {
    if (want.includes(n) && !statSync(join(dir, n)).isFile()) extra.push(`${n} (not a file)`);
  }
  if (missing.length || extra.length) {
    throw new Error(
      [missing.length && `missing: ${missing.join(', ')}`, extra.length && `unexpected: ${extra.join(', ')}`].filter(Boolean).join('; '),
    );
  }
  console.log(`${dir}: the ${want.length} expected files of ${v}, nothing else`);
}

const decode = (b64) => Buffer.from(b64.trim(), 'base64').toString('utf8');

/** The second line of a minisign file, decoded (the first is the untrusted comment). */
function payload(text, what) {
  const line = text.replace(/\r/g, '').split('\n')[1];
  if (!line) throw new Error(`${what}: not a minisign file`);
  return Buffer.from(line.trim(), 'base64');
}

/** Checks a minisign signature (text) of `data` with `publicKey` (text); returns the signed version. */
function verifyMinisign(publicKey, signature, data) {
  const pk = payload(publicKey, 'public key');
  if (pk.length !== 42 || pk.subarray(0, 2).toString() !== 'Ed') throw new Error('public key: not an Ed25519 minisign key');
  const lines = signature.replace(/\r/g, '').split('\n');
  const sig = payload(signature, 'signature');
  if (sig.length !== 74) throw new Error('signature: wrong length');
  if (!sig.subarray(2, 10).equals(pk.subarray(2, 10))) throw new Error('signature: made with another key');
  const key = createPublicKey({ key: Buffer.concat([Buffer.from('302a300506032b6570032100', 'hex'), pk.subarray(10)]), format: 'der', type: 'spki' });
  const algorithm = sig.subarray(0, 2).toString();
  const signed = algorithm === 'ED' ? createHash('blake2b512').update(data).digest() : algorithm === 'Ed' ? data : null;
  if (!signed) throw new Error('signature: unknown algorithm');
  if (!verify(null, signed, key, sig.subarray(10))) throw new Error('signature: does not match the file');
  const commentLine = lines[2] ?? '';
  if (!commentLine.startsWith('trusted comment: ')) throw new Error('trusted comment: missing');
  const comment = commentLine.slice('trusted comment: '.length);
  const global = Buffer.from((lines[3] ?? '').trim(), 'base64');
  if (!verify(null, Buffer.concat([sig.subarray(10), Buffer.from(comment)]), key, global)) {
    throw new Error('trusted comment: does not match its signature');
  }
  return /(?:^|\t)version:([^\t]+)/.exec(comment)?.[1] ?? null;
}

function verifyFiles(dir, v, pubkey, files) {
  if (files.length === 0) throw new Error('no file to verify');
  const publicKey = decode(pubkey);
  for (const name of files) {
    let version;
    try {
      version = verifyMinisign(publicKey, decode(readFileSync(join(dir, `${name}.sig`), 'utf8')), readFileSync(join(dir, name)));
    } catch (e) {
      throw new Error(`${name}: ${e.code === 'ENOENT' ? 'missing file or signature' : e.message}`);
    }
    if (version !== v) throw new Error(`${name}: signed for version ${version ?? '(none)'}, not ${v}`);
    console.log(`${name}: signature verified (version ${version})`);
  }
}

function latest(dir, v, base, notesFile, out) {
  const platforms = {};
  for (const [key, name] of manifestKeys(v)) {
    const signature = readFileSync(join(dir, `${name}.sig`), 'utf8').trim();
    if (!signature) throw new Error(`${name}.sig: empty`);
    platforms[key] = { signature, url: `${base}/${name}` };
  }
  const manifest = { version: v, notes: readFileSync(notesFile, 'utf8').trim(), pub_date: new Date().toISOString(), platforms };
  writeFileSync(out, JSON.stringify(manifest, null, 2) + '\n');
  console.log(`${out}: ${Object.keys(platforms).join(', ')}`);
}

function main(argv) {
  const [cmd, ...a] = argv;
  const version = cmd === 'names' ? a[0] : a[1];
  if (!/^\d+\.\d+\.\d+$/.test(version ?? '')) throw new Error('usage: see the head of release.mjs (version X.Y.Z)');
  switch (cmd) {
    case 'names':
      console.log(names(a[0], a[1]).join('\n'));
      break;
    case 'check':
      check(a[0], a[1], a[2]);
      break;
    case 'verify':
      verifyFiles(a[0], a[1], a[2], a.slice(3));
      break;
    case 'latest':
      latest(a[0], a[1], a[2], a[3], a[4]);
      break;
    default:
      throw new Error('usage: see the head of release.mjs');
  }
}

try {
  main(process.argv.slice(2));
} catch (e) {
  console.error(`::error::${e instanceof Error ? e.message : String(e)}`);
  process.exit(1);
}
