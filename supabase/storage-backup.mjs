// CULMIO Storage backup/restore helper (PHASE G-12).
// SAFETY: this tool refuses any non-localhost Supabase URL, so it can never
// touch production. It operates only on the caller's own folder in the
// profile-avatars bucket, using the caller's own access token (RLS applies).
// Usage:
//   SUPABASE_URL=http://127.0.0.1:30004 SUPABASE_ANON_KEY=... ACCESS_TOKEN=... \
//     node storage-backup.mjs backup  <user-id> <out-dir>
//     node storage-backup.mjs restore <user-id> <in-dir>
// Keys/tokens come from the environment only and are never printed.
import { createHash } from "node:crypto";
import { mkdir, readFile, readdir, writeFile } from "node:fs/promises";
import path from "node:path";

const [mode, userId, dir] = process.argv.slice(2);
const base = (process.env.SUPABASE_URL || "").replace(/\/+$/, "");
const anonKey = process.env.SUPABASE_ANON_KEY || "";
const token = process.env.ACCESS_TOKEN || "";
const BUCKET = "profile-avatars";

function fail(message) { console.error(message); process.exit(1); }
if (!["backup", "restore"].includes(mode) || !userId || !dir) {
  fail("usage: storage-backup.mjs backup|restore <user-id> <dir>");
}
let host = "";
try { host = new URL(base).hostname; } catch { fail("SUPABASE_URL is not a valid URL"); }
if (!["127.0.0.1", "localhost", "::1"].includes(host)) {
  fail("refusing non-localhost SUPABASE_URL (production protection)");
}
if (!anonKey || !token) fail("SUPABASE_ANON_KEY and ACCESS_TOKEN are required");

const headers = { apikey: anonKey, Authorization: `Bearer ${token}` };
const sha256 = (buf) => createHash("sha256").update(buf).digest("hex");

async function listObjects() {
  const res = await fetch(`${base}/storage/v1/object/list/${BUCKET}`, {
    method: "POST",
    headers: { ...headers, "Content-Type": "application/json" },
    body: JSON.stringify({ prefix: userId, limit: 1000 }),
  });
  if (!res.ok) fail(`list failed (${res.status})`);
  const rows = await res.json();
  return rows.filter((r) => r && r.name && r.id).map((r) => r.name);
}

if (mode === "backup") {
  await mkdir(dir, { recursive: true });
  const names = await listObjects();
  const manifest = [];
  for (const name of names) {
    const res = await fetch(`${base}/storage/v1/object/${BUCKET}/${userId}/${encodeURIComponent(name)}`, { headers });
    if (!res.ok) fail(`download failed for ${name} (${res.status})`);
    const buf = Buffer.from(await res.arrayBuffer());
    await writeFile(path.join(dir, name), buf);
    manifest.push({ name, bytes: buf.length, sha256: sha256(buf) });
  }
  await writeFile(path.join(dir, "manifest.json"), JSON.stringify(manifest, null, 2));
  console.log(`backed up ${manifest.length} object(s)`);
} else {
  const manifest = JSON.parse(await readFile(path.join(dir, "manifest.json"), "utf8"));
  for (const entry of manifest) {
    const buf = await readFile(path.join(dir, entry.name));
    if (sha256(buf) !== entry.sha256) fail(`hash mismatch for ${entry.name}; not restoring`);
    const res = await fetch(`${base}/storage/v1/object/${BUCKET}/${userId}/${encodeURIComponent(entry.name)}`, {
      method: "POST",
      headers: { ...headers, "Content-Type": "image/png", "x-upsert": "true" },
      body: buf,
    });
    if (!res.ok) fail(`restore failed for ${entry.name} (${res.status})`);
  }
  const names = await listObjects();
  console.log(`restored ${manifest.length} object(s); bucket now lists ${names.length} in own folder`);
}
