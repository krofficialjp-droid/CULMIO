// CULMIO ADMIN CENTER (PHASE F, local only — not deployed).
// - 管理者権限はサーバー側でのみ判定する。クライアントの表示・フラグは信用しない。
// - 手順: JWT検証 -> food_master_admins 照合（失効済みは無効）-> 操作。
// - 書き込みは環境変数 CULMIO_ADMIN_WRITES_ENABLED=true のときだけ有効。
//   既定は無効で、status / dashboard（読み取り）だけが動く。
// - official栄養・アレルゲン確定・レシピverified化は証拠情報がそろわない限り拒否する。
// - すべての書き込み試行（成功・拒否・失敗）を監査ログへ記録する。
//   パスワード・APIキー等の秘密情報はログに書かない。

const ALLOWED_ORIGIN = "https://krofficialjp-droid.github.io";
const MAX_BODY_BYTES = 100_000;

type JsonObject = Record<string, unknown>;

function isAllowedOrigin(origin: string | null): boolean {
  if (!origin) return true; // 非ブラウザ呼び出し。認証は別途必須。
  if (origin === ALLOWED_ORIGIN) return true;
  return /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(origin);
}

function corsHeaders(req: Request): HeadersInit {
  const origin = req.headers.get("Origin");
  const headers: Record<string, string> = {
    "Vary": "Origin",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Headers": "authorization, apikey, content-type",
    "Access-Control-Max-Age": "86400",
  };
  if (origin && isAllowedOrigin(origin)) {
    headers["Access-Control-Allow-Origin"] = origin;
  }
  return headers;
}

function jsonResponse(req: Request, status: number, body: JsonObject): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders(req),
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

function asObject(value: unknown): JsonObject {
  return value && typeof value === "object" && !Array.isArray(value)
    ? value as JsonObject
    : {};
}

function cleanText(value: unknown, maxLength: number): string {
  return typeof value === "string"
    ? value.replace(/\u0000/g, "").trim().slice(0, maxLength)
    : "";
}

function isHttpsUrl(value: string): boolean {
  try {
    return new URL(value).protocol === "https:";
  } catch {
    return false;
  }
}

async function rest(
  supabaseUrl: string,
  serviceRoleKey: string,
  path: string,
  init: RequestInit,
): Promise<Response> {
  return fetch(supabaseUrl + path, {
    ...init,
    headers: {
      "apikey": serviceRoleKey,
      "Authorization": `Bearer ${serviceRoleKey}`,
      "Content-Type": "application/json",
      ...(init.headers || {}),
    },
  });
}

async function verifyUser(
  supabaseUrl: string,
  serviceRoleKey: string,
  accessToken: string,
): Promise<string | null> {
  const res = await fetch(supabaseUrl + "/auth/v1/user", {
    headers: {
      "apikey": serviceRoleKey,
      "Authorization": `Bearer ${accessToken}`,
    },
  });
  if (!res.ok) return null;
  const user = asObject(await res.json().catch(() => null));
  return typeof user.id === "string" && user.id ? user.id : null;
}

async function adminRole(
  supabaseUrl: string,
  serviceRoleKey: string,
  userId: string,
): Promise<string | null> {
  const res = await rest(
    supabaseUrl,
    serviceRoleKey,
    `/rest/v1/food_master_admins?select=role&user_id=eq.${encodeURIComponent(userId)}&revoked_at=is.null&limit=1`,
    { method: "GET" },
  );
  if (!res.ok) return null;
  const rows = await res.json().catch(() => []);
  const role = Array.isArray(rows) && rows[0] ? cleanText(rows[0].role, 20) : "";
  return role === "admin" || role === "editor" ? role : null;
}

async function audit(
  supabaseUrl: string,
  serviceRoleKey: string,
  entry: {
    actorId: string;
    entityType: string;
    entityId: string;
    action: string;
    result: "success" | "failure" | "rejected";
    reason: string;
    before: unknown;
    after: unknown;
  },
): Promise<boolean> {
  const res = await rest(supabaseUrl, serviceRoleKey, "/rest/v1/food_master_audit_log", {
    method: "POST",
    headers: { "Prefer": "return=minimal" },
    body: JSON.stringify({
      actor_id: entry.actorId,
      entity_type: entry.entityType.slice(0, 60),
      entity_id: entry.entityId.slice(0, 120),
      action: entry.action.slice(0, 60),
      result: entry.result,
      reason: entry.reason.slice(0, 500),
      before_data: entry.before ?? null,
      after_data: entry.after ?? null,
    }),
  });
  return res.ok;
}

// 証拠ゲート: 根拠なしの確定登録をサーバー側で拒否する。
function validateWrite(action: string, data: JsonObject): string | null {
  if (action === "set_official_nutrition") {
    if (cleanText(data.matchStatus, 30) !== "exact_match") return "exact_matchでない栄養はofficialにできません。";
    if (!cleanText(data.foodNumber, 20)) return "食品番号が必要です。";
    if (!isHttpsUrl(cleanText(data.sourceUrl, 500))) return "出典URL（https）が必要です。";
    if (!cleanText(data.verifiedAt, 40)) return "確認日が必要です。";
    return null;
  }
  if (action === "set_allergen_status") {
    const status = cleanText(data.status, 30);
    if (status === "confirmed_present" || status === "confirmed_absent") {
      if (!cleanText(data.productName, 200)) return "対象商品・原材料が必要です。";
      if (!isHttpsUrl(cleanText(data.sourceUrl, 500))) return "出典URL（https）が必要です。";
      if (!cleanText(data.verifiedAt, 40)) return "確認日が必要です。";
    }
    return null;
  }
  if (action === "set_recipe_verification") {
    const status = cleanText(data.status, 30);
    if (status === "verified" || status === "reviewed") {
      if (!cleanText(data.evidence, 500)) return "検証根拠（実調理・出典等）が必要です。";
      if (!cleanText(data.verifiedAt, 40)) return "確認日が必要です。";
    }
    return null;
  }
  return "不明な操作です。";
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (!isAllowedOrigin(req.headers.get("Origin"))) {
    return jsonResponse(req, 403, { code: "origin_not_allowed", message: "この場所からは利用できません。" });
  }
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders(req) });
  }
  if (req.method !== "POST") {
    return jsonResponse(req, 405, { code: "method_not_allowed", message: "送信方法が正しくありません。" });
  }
  const authorization = req.headers.get("Authorization") || "";
  const accessToken = authorization.startsWith("Bearer ")
    ? authorization.slice("Bearer ".length).trim()
    : "";
  if (!accessToken) {
    return jsonResponse(req, 401, { code: "login_required", message: "ログインが必要です。" });
  }
  const supabaseUrl = (Deno.env.get("SUPABASE_URL") || "").replace(/\/+$/, "");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse(req, 503, { code: "server_not_configured", message: "管理機能のサーバー設定が完了していません。" });
  }
  const rawBody = await req.text().catch(() => "");
  if (new TextEncoder().encode(rawBody).byteLength > MAX_BODY_BYTES) {
    return jsonResponse(req, 413, { code: "request_too_large", message: "送信内容が大きすぎます。" });
  }
  let payload: JsonObject;
  try {
    payload = asObject(JSON.parse(rawBody || "{}"));
  } catch {
    return jsonResponse(req, 400, { code: "invalid_request", message: "送信内容の形が正しくありません。" });
  }
  const action = cleanText(payload.action, 60) || "status";

  const userId = await verifyUser(supabaseUrl, serviceRoleKey, accessToken).catch(() => null);
  if (!userId) {
    return jsonResponse(req, 401, { code: "login_required", message: "ログインの有効期限が切れています。" });
  }
  const role = await adminRole(supabaseUrl, serviceRoleKey, userId).catch(() => null);
  if (!role) {
    // 一般ユーザーはここで止まる。管理データは一切返さない。
    return jsonResponse(req, 403, { code: "not_admin", message: "管理者権限がありません。" });
  }

  const writesEnabled = Deno.env.get("CULMIO_ADMIN_WRITES_ENABLED") === "true";

  if (action === "status") {
    return jsonResponse(req, 200, { role, writesEnabled });
  }
  if (action === "dashboard") {
    // 取得できるものだけ返す。未接続の指標は null（仮表示しない）。
    const count = async (table: string): Promise<number | null> => {
      const res = await rest(supabaseUrl, serviceRoleKey, `/rest/v1/${table}?select=id`, {
        method: "HEAD",
        headers: { "Prefer": "count=exact" },
      }).catch(() => null);
      if (!res || !res.ok) return null;
      const range = res.headers.get("content-range") || "";
      const total = Number(range.split("/")[1]);
      return Number.isFinite(total) ? total : null;
    };
    return jsonResponse(req, 200, {
      role,
      writesEnabled,
      dbIngredients: await count("ingredients"),
      dbRecipes: await count("recipes"),
      users: null, // 未接続
      aiUsage: null, // 未接続（集計未実装）
      errors: null, // 未接続
      notifications: null, // 未接続
      support: await count("support_messages"),
    });
  }

  // 書き込み系: 無効時は監査ログに拒否を残して止める。
  const entityType = cleanText(payload.entityType, 60);
  const entityId = cleanText(payload.entityId, 120);
  const reason = cleanText(payload.reason, 500);
  const data = asObject(payload.data);
  if (!entityType || !entityId || !reason) {
    return jsonResponse(req, 400, { code: "invalid_request", message: "対象・ID・操作理由が必要です。" });
  }
  if (!writesEnabled) {
    await audit(supabaseUrl, serviceRoleKey, {
      actorId: userId, entityType, entityId, action,
      result: "rejected", reason: "writes_disabled: " + reason, before: null, after: null,
    }).catch(() => false);
    return jsonResponse(req, 501, { code: "writes_disabled", message: "書き込み機能はまだ開放されていません。" });
  }
  const gateError = validateWrite(action, data);
  if (gateError) {
    await audit(supabaseUrl, serviceRoleKey, {
      actorId: userId, entityType, entityId, action,
      result: "rejected", reason: gateError + " / " + reason, before: null, after: data,
    }).catch(() => false);
    return jsonResponse(req, 422, { code: "evidence_required", message: gateError });
  }
  // 実テーブルへの反映は seed・バックアップ復元検証が済むまで実装しない。
  // ここに到達しても未反映であることを正直に返し、監査ログへ残す。
  await audit(supabaseUrl, serviceRoleKey, {
    actorId: userId, entityType, entityId, action,
    result: "failure", reason: "apply_not_implemented: " + reason, before: null, after: data,
  }).catch(() => false);
  return jsonResponse(req, 501, { code: "apply_not_implemented", message: "反映処理は未実装です（seed・バックアップ検証待ち）。" });
});
