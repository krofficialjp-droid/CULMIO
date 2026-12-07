# CULMIO テスト環境・Migration・バックアップ手順（PHASE G-2）

ローカル／テスト専用。本番DBをテスト環境として使わない。seed・fixtureを本番で実行しない。

## 1. 環境の現状（2026-12-08 実測）

| 項目 | 結果 |
|---|---|
| Docker | 未導入（`docker: command not found`） |
| Supabase CLI | 未導入 |
| PostgreSQL（psql/postgres/pg_dump） | 未導入 |
| Deno | 未導入 |
| Node.js | v24.22.1 利用可 |

このため現時点ではローカルSupabaseを起動できず、実操作テストは実施できない。
テスト専用Supabaseプロジェクトの作成可否は、アカウント所有者（ke）の操作が必要で、
こちらでは作成していない（本番プロジェクトとは別に新規作成する必要がある）。

## 2. テスト環境の用意（どちらか）

### 第一候補: Docker + Supabase CLI（ローカル）
1. Docker Desktop（または互換ランタイム）とSupabase CLIをインストールする。
2. `cd cooking-app && supabase start`（`supabase/config.toml` は既存。project_id は `CULMIO`）。
3. `supabase db reset` で migration 18件 → `seed.sql` の順に適用される。
4. AuthでテストユーザーA/B/管理者（`@example.test`）を作成し、`test-fixtures.sql` を実行する。
5. Edge Functionは `supabase functions serve`（DenoはCLI同梱）でローカル実行する。

### 第二候補: テスト専用Supabaseプロジェクト
1. Supabaseダッシュボードで本番とは別の新規プロジェクトを作る（名前例: `CULMIO-TEST`）。
2. SQL Editorで migration をファイル名順に1件ずつ実行する（または `supabase link --project-ref <テスト用ref>` 後に `supabase db push`）。
3. `seed.sql` → テストユーザー作成 → `test-fixtures.sql` の順に実行する。
4. 接続先URL・キーは `.env.test` にのみ保存し、本番の `.env` と混ぜない。コミットしない。

どちらも用意できない間は、PHASE G実操作（RLS・A/B分離・管理者・監査ログ・復元）は保留とする。

## 3. Seedデータ

- 生成: `node supabase/generate-seed.mjs`（`index.html` 内蔵マスターから `seed.sql` を再生成。件数不一致時は書き出さず失敗する）
- 内容: 食材カテゴリ15、食材712、別名971、栄養465（estimated・公式ではない）、レシピカテゴリ7、レシピ330（generated・検証済みではない）、材料参照1,822
- 個人情報・認証情報なし。本番データの複製ではなく、アプリ内蔵マスターの再現。
- 再実行可能（`on conflict` で冪等）。
- ユーザーA/B/管理者・お気に入り・監査ログ用データ: `test-fixtures.sql`（パスワードは含まない。Authユーザー作成が前提で、無ければ例外で停止）
- 会話履歴テーブルは存在しない（AI利用回数の `ai_usage` のみ）ため、会話seedは対象外。

## 4. Migration（18件・適用順）

ファイル名順＝適用順。既存migrationは書き換えず、修正は新規migrationで行う。

| # | ファイル | 概要 |
|---|---|---|
| 1 | 20261207111200_culmio_initial.sql | 基本テーブル12件・トリガー4件 |
| 2 | 20261207120000_culmio_hardening.sql | ポリシー強化 |
| 3 | 20261207121000_culmio_additional_hardening.sql | 追加強化・トリガー3件 |
| 4 | 20261207130000_culmio_quality_hardening.sql | 品質強化・招待失効トリガー2件 |
| 5 | 20261207133000_culmio_profile_group_sharing.sql | プロフィール／グループ共有・トリガー2件 |
| 6 | 20261207135500_culmio_fix_join_group_invite.sql | 招待参加関数修正 |
| 7 | 20261207144000_culmio_ai_usage.sql | AI利用回数 |
| 8 | 20261207150000_culmio_completion.sql | 個人同期・サポート・Push・トリガー1件 |
| 9 | 20261207163000_culmio_support_email.sql | サポートメール列 |
| 10 | 20261207220000_culmio_menu_cookpad_url.sql | 献立Cookpad URL列 |
| 11 | 20261207233000_culmio_ai_limit_200.sql | AI上限200（後に上書き） |
| 12 | 20261207233500_culmio_ai_limit_10000.sql | AI上限10000 |
| 13 | 20261207240000_culmio_food_master.sql | 食材/レシピ系22テーブル（seedなし） |
| 14 | 20261208001000_culmio_food_master_phase2.sql | アレルゲン詳細・献立栄養 |
| 15 | 20261208002000_culmio_food_master_phase3.sql | スキーマのみ |
| 16 | 20261208003000_culmio_food_master_phase4.sql | 出典・監査ログ・改訂履歴 |
| 17 | 20261208004000_culmio_food_master_phase5.sql | 実データ収集構造・管理者テーブル |
| 18 | 20261208005000_culmio_admin_center_phase_f.sql | 管理者権限・監査append-only・読み取り専用化 |

- テーブル合計46件、全件RLS有効化がmigration内に存在。
- トリガー12件は全て直前に `drop trigger if exists` があり、再実行で重複エラーにはならない
  （PHASE G報告の「再実行対策なし」は誤りで、本書で訂正する）。
  ただし関数・ポリシーを含むmigration全体の手貼り再実行は想定外。適用管理はSupabase CLI／migration履歴に任せる。
- 適用前後比較クエリ（テストDBで実行）:
  ```sql
  select count(*) from information_schema.tables where table_schema='public';
  select count(*) from pg_policies where schemaname='public';
  select tablename, rowsecurity from pg_tables where schemaname='public' order by 1;
  select grantee, table_name, privilege_type from information_schema.role_table_grants
   where table_schema='public' and grantee in ('anon','public') order by 1,2,3; -- 0件が期待値
  ```

### ロールバック方針
- 原則: テストDBは `supabase db reset`（全migration＋seed再適用）で戻す。これが最も確実。
- 個別migrationの手動ロールバック手順が明記されているのは #18 のみ（ファイル末尾コメント）。
- #1〜#17 は「追加のみ」が基本で、列・テーブル削除を伴う逆向きSQLは未整備。
  本番適用前に必要になった場合は、新規migrationとして逆向き変更を書き、テストDBで検証してから使う。
- データを消すロールバックは本番では行わない。まずバックアップ（次項）。

## 5. バックアップ・復元（テストDB）

- 形式: `pg_dump` によるSQLダンプ（スキーマ＋データ）。ローカルSupabaseでは
  `supabase db dump --local -f backup-test.sql`、テスト専用プロジェクトでは接続文字列を指定して `pg_dump`。
- 対象: `public` スキーマ全46テーブル。Authユーザーはダンプ対象外のため、復元後にテストユーザーを再作成し `test-fixtures.sql` を再実行する。
- 保存先: リポジトリ外（例: `~/culmio-test-backups/`）。ダンプにはテストデータのみ含める。
- 暗号化: 保存時はOSの暗号化フォルダ／パスワード付きアーカイブを使い、パスワードは別管理。
- 復元: 空のテストDBに `psql -f backup-test.sql` → 件数確認クエリ（seed末尾の検証SELECT＋下記）→ アプリ接続確認。
  ```sql
  select (select count(*) from public.ingredients) as ingredients,   -- 712
         (select count(*) from public.recipes) as recipes,           -- 330
         (select count(*) from public.recipe_ingredients) as refs;   -- 1822
  select count(*) from public.recipe_ingredients ri
   left join public.ingredients i on i.id = ri.ingredient_id where i.id is null; -- 0
  ```
- 失敗時: 復元先を破棄して `supabase db reset` からやり直す。元のバックアップファイルは上書きしない（日時付きで世代管理）。
- 注意: 上記は手順の整備まで。実際の取得・復元はテスト環境が用意できてから実施する（未実施）。

## 6. セキュリティ（接続分離）

- 本番URL・本番キーをテストコード／seed／fixtureに書かない（本書・seed・fixtureに実値なしを確認済み）。
- テスト用認証情報は `.env.test` のみ、コミット禁止。service_roleキーをフロントエンドに入れない。
- テストデータ削除範囲: テストユーザー削除でプロフィール等はcascade。監査ログはappend-onlyのためDBリセットでのみ消える。
- `seed.sql` / `test-fixtures.sql` は冒頭にテスト専用と明記。fixtureはテストユーザーが無いDBでは例外停止する。

## 7. PHASE G-3 誤投入防止（実装済み・ローカル検証済み）

- 実行経路は `supabase/run-test-sql.mjs` のみ。SQL Editorへの直接貼り付けは禁止
  （seed/fixture冒頭にも明記）。`supabase db reset` はローカルDB専用で、
  `--linked` を付けたリセットは禁止。
- ガード条件（すべて満たさないと書き込みゼロで終了コード2）:
  1. `.env.test`（Git管理外。`.gitignore` 済み）にテストref・許可リスト・接続文字列がある
  2. refが本番プロジェクトrefと一致しない（許可リストに入っていても拒否）
  3. refが許可リストに含まれる
  4. 接続先URLのホスト名またはユーザー名からrefを確認できる
     （`local` の場合は接続先が localhost / 127.0.0.1 のみ）
  5. 実行前に接続先ref・ホスト・投入対象件数を表示し、`--confirm=<ref>` の明示確認が一致する
- ローカルで6ケース検証済み: 識別情報なし／本番ref／許可リスト外／URL不一致／
  confirm不一致はいずれも拒否、正常系は表示のみで書き込みなし。
  実際のDBへの投入は未実施（テスト環境なし）。
- seed再実行性: 全7INSERTが `on conflict` 付き。更新範囲はマスター列のみ
  （名前・カテゴリ・栄養値・分量等）で、ユーザーデータには触れない。
  ファイル全体が単一トランザクション＋`ON_ERROR_STOP` のため途中失敗で部分投入にならない。
- fixture: A/B/管理者は別ユーザー。管理者付与はfixture内のみ、失効は
  `food_master_admins.revoked_at` を立てる（テストDB内）。終了後はAuthユーザー3件削除で
  cascade、監査ログはappend-onlyのためDBリセットでのみ消去。

## 8. ロールバック方針（#1〜#17）

- テストDB: `supabase db reset`（ローカルのみ）またはテスト専用プロジェクトの作り直しが原則。
- #1〜#17は追加型（テーブル・列・ポリシー・関数追加と権限調整）が中心で、
  個別の逆向きSQLは未整備。戻す必要が生じたら既存migrationを書き換えず、
  新規migrationとして逆向き変更を書き、テストDBで検証してから使う。
- #18のみファイル末尾にロールバック手順あり。
- 本番ではデータを消すロールバックをしない。適用前にバックアップを取る。

## 9. テスト環境構築の2案（ユーザー側操作）

### A. Docker + Supabase CLI（ローカル）
- 必要なもの: Docker Desktop（無料枠あり、商用利用条件は要確認）とSupabase CLI（無料）。
  keのPCへのインストールが必要。この実行環境にはDockerが無く、こちらでは構築できない。
- 費用: 原則無料。作業場所はkeのPC。
- 注意: `supabase start` 後、seedは `db reset` で自動適用される（ローカルDBのみ）。
  fixtureはAuthユーザー作成後にガード経由で実行。

### B. テスト専用Supabaseプロジェクト
- 必要なもの: keのSupabaseアカウントで新規プロジェクト作成（本番と別）。
  無料プランのプロジェクト数上限に当たる場合は有料化の可能性あり（要確認、カード登録が必要になる場合がある）。
- 費用: 無料枠内なら0円。上限超過時は要相談。
- 注意: 作成後、テストrefを `.env.test` の許可リストに入れる。migrationは
  `supabase link --project-ref <テストref>` 後に `db push`、seed/fixtureはガード経由のみ。
  本番refを許可リストに入れないこと（ガードが拒否する）。
