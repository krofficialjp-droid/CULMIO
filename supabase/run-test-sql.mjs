#!/usr/bin/env node
// CULMIO PHASE G-3: seed/fixture 誤投入防止ランナー（テスト環境専用）
// seed.sql / test-fixtures.sql は SQL Editor 等で直接実行せず、必ずこの
// スクリプト経由で実行すること。接続先が検証できない場合は一切書き込まない。
//
// 必須の環境変数（.env.test にのみ保存。Git管理外）:
//   CULMIO_TEST_PROJECT_REF        テスト専用プロジェクトのref（ローカルは "local"）
//   CULMIO_TEST_PROJECT_ALLOWLIST  許可するrefのカンマ区切り（ref自身を含むこと）
//   CULMIO_TEST_DB_URL             テストDB接続文字列（パスワード含む。表示しない）
// 実行:
//   node supabase/run-test-sql.mjs seed            # 検証と表示のみ（書き込みなし）
//   node supabase/run-test-sql.mjs seed --confirm=<ref>   # 明示確認つきで実行
//   node supabase/run-test-sql.mjs fixtures --confirm=<ref>
import { readFileSync, existsSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, "..");

// 本番プロジェクトref（公開URLに含まれる識別子。秘密情報ではない）。
// ここに一致する接続先は、許可リストに入っていても常に拒否する。
const PRODUCTION_PROJECT_REF = "oumpmgmqonwkdfxithir";

const TARGETS = {
  seed: {
    file: join(here, "seed.sql"),
    summary:
      "食材カテゴリ15 / 食材712 / 別名971 / 栄養465(estimated) / レシピカテゴリ7 / レシピ330(generated) / 材料参照1822",
  },
  fixtures: {
    file: join(here, "test-fixtures.sql"),
    summary: "プロフィール3(A/B/管理者) / お気に入り2 / 管理者付与1 / 監査ログ1",
  },
};

function fail(message) {
  console.error(`[拒否] ${message}`);
  console.error("書き込みは実行していません。");
  process.exit(2);
}

// .env.test を読む（無ければ環境変数のみ）。値は表示しない。
function loadEnvTest() {
  const path = join(root, ".env.test");
  if (!existsSync(path)) return;
  for (const line of readFileSync(path, "utf8").split(/\r?\n/)) {
    const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/);
    if (m && !(m[1] in process.env)) process.env[m[1]] = m[2].replace(/^["']|["']$/g, "");
  }
}

loadEnvTest();
const [targetName, ...rest] = process.argv.slice(2);
const target = TARGETS[targetName];
if (!target) fail("対象は seed か fixtures を指定してください。");

const ref = (process.env.CULMIO_TEST_PROJECT_REF || "").trim();
const allowlist = (process.env.CULMIO_TEST_PROJECT_ALLOWLIST || "")
  .split(",").map((s) => s.trim()).filter(Boolean);
const dbUrl = (process.env.CULMIO_TEST_DB_URL || "").trim();

if (!ref) fail("CULMIO_TEST_PROJECT_REF が未設定です（テスト環境識別情報なし）。");
if (ref === PRODUCTION_PROJECT_REF) fail("本番プロジェクトrefです。テスト投入は禁止されています。");
if (!allowlist.length) fail("CULMIO_TEST_PROJECT_ALLOWLIST が未設定です。");
if (allowlist.includes(PRODUCTION_PROJECT_REF)) fail("許可リストに本番refが含まれています。設定を直してください。");
if (!allowlist.includes(ref)) fail(`ref「${ref}」は許可リストにありません。`);
if (!dbUrl) fail("CULMIO_TEST_DB_URL が未設定です。");

let url;
try { url = new URL(dbUrl); } catch { fail("CULMIO_TEST_DB_URL の形式が不正です。"); }
if (url.hostname.includes(PRODUCTION_PROJECT_REF)) fail("接続先ホストが本番プロジェクトです。");
const isLocal = ["localhost", "127.0.0.1", "::1"].includes(url.hostname);
if (ref === "local") {
  if (!isLocal) fail('ref="local" なのに接続先がローカルではありません。');
} else if (!isLocal && !url.hostname.includes(ref)) {
  // Supabase の pooler ホスト名には ref が含まれない場合があるため、
  // ユーザー名 (postgres.<ref>) も確認する。どちらにも無ければ拒否。
  if (!decodeURIComponent(url.username).includes(ref)) {
    fail("接続先URLからテストrefを確認できません（ホスト名・ユーザー名とも不一致）。");
  }
}

console.log("=== CULMIO テスト投入の事前確認 ===");
console.log(`対象ファイル : ${target.file}`);
console.log(`投入対象件数 : ${target.summary}`);
console.log(`接続先ref    : ${ref}${isLocal ? " (ローカルDB)" : ""}`);
console.log(`接続先ホスト : ${url.hostname}:${url.port || "(既定)"} / DB=${url.pathname.slice(1)}`);
console.log("接続文字列・パスワードは表示しません。");

const confirmArg = rest.find((a) => a.startsWith("--confirm="));
if (!confirmArg) {
  console.log(`\n検証のみで終了しました（書き込みなし）。実行するには --confirm=${ref} を付けてください。`);
  process.exit(0);
}
if (confirmArg.slice("--confirm=".length) !== ref) {
  fail("--confirm の値が接続先refと一致しません。");
}

// psql で実行。ON_ERROR_STOP + ファイル内の begin/commit により、
// 途中失敗時はトランザクション全体がロールバックされ部分投入にならない。
const result = spawnSync(
  "psql",
  ["-v", "ON_ERROR_STOP=1", "-f", target.file, dbUrl],
  { stdio: "inherit" }
);
if (result.error) fail(`psql を実行できません: ${result.error.message}`);
process.exit(result.status ?? 1);
