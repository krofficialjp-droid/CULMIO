// CULMIO AIシェフ
// - ログイン済みユーザーだけが利用できます。
// - GEMINI_API_KEY は Supabase Edge Function secret にだけ保存します。
// - 名前・メール・プロフィールは受け取りません。料理に必要な最小限のcontextだけを扱います。

const ALLOWED_ORIGIN = "https://krofficialjp-droid.github.io";
const DAILY_LIMIT = 10000;
const MAX_BODY_BYTES = 4_000_000;
const MAX_MESSAGE_LENGTH = 1_000;
const MAX_HISTORY_ITEMS = 6;
const MAX_INVENTORY_ITEMS = 60;
const MAX_LIST_ITEMS = 30;
const MAX_OUTPUT_CHARS = 6_000;
const DEFAULT_MODEL = "gemini-3.5-flash-lite";

type JsonObject = Record<string, unknown>;

type InventoryItem = {
  name: string;
  grams: number;
  storage: string;
  expiryType: "best" | "use" | "none";
  expiryDate: string;
};

type AiContext = {
  servings: number;
  inventory: InventoryItem[];
  registeredRecipes: { name: string; ingredients: string[] }[];
  allergies: string[];
  dislikes: string[];
  favoriteGenres: string[];
  priority: string;
  spice: string;
  taste: string;
};

type HistoryItem = {
  role: "user" | "assistant";
  text: string;
};

function isAllowedOrigin(origin: string | null): boolean {
  if (!origin) return true; // curl等の非ブラウザ呼び出し。認証は別途必須。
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

function jsonResponse(
  req: Request,
  status: number,
  body: JsonObject,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders(req),
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

function errorResponse(
  req: Request,
  status: number,
  code: string,
  message: string,
): Response {
  return jsonResponse(req, status, { code, message });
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

function cleanStringList(value: unknown, maxItems: number): string[] {
  if (!Array.isArray(value)) return [];
  const result: string[] = [];
  for (const item of value.slice(0, maxItems)) {
    const text = cleanText(item, 40);
    if (text && !result.includes(text)) result.push(text);
  }
  return result;
}

function cleanEnum(
  value: unknown,
  allowed: string[],
  fallback: string,
): string {
  const text = cleanText(value, 40);
  return allowed.includes(text) ? text : fallback;
}

function sanitizeContext(value: unknown): AiContext {
  const context = asObject(value);
  const rawInventory = Array.isArray(context.inventory)
    ? context.inventory.slice(0, MAX_INVENTORY_ITEMS)
    : [];
  const inventory: InventoryItem[] = [];

  for (const rawItem of rawInventory) {
    const item = asObject(rawItem);
    const name = cleanText(item.name, 40);
    const grams = Number(item.grams);
    if (!name || !Number.isFinite(grams) || grams <= 0) continue;
    const expiryType = cleanEnum(
      item.expiryType,
      ["best", "use", "none"],
      "none",
    ) as InventoryItem["expiryType"];
    const expiryDate = cleanText(item.expiryDate, 10);
    inventory.push({
      name,
      grams: Math.min(100_000, Math.round(grams * 10) / 10),
      storage: cleanEnum(
        item.storage,
        ["冷蔵", "冷凍", "常温", "野菜室", "その他"],
        "冷蔵",
      ),
      expiryType: /^\d{4}-\d{2}-\d{2}$/.test(expiryDate)
        ? expiryType
        : "none",
      expiryDate: /^\d{4}-\d{2}-\d{2}$/.test(expiryDate) ? expiryDate : "",
    });
  }

  const rawRecipes = Array.isArray(context.registeredRecipes) ? context.registeredRecipes.slice(0, 8) : [];
  const registeredRecipes = rawRecipes.flatMap((raw) => {
    const item = asObject(raw);
    const name = cleanText(item.name, 60);
    return name ? [{ name, ingredients: cleanStringList(item.ingredients, 12) }] : [];
  });
  const servings = Number(context.servings);
  return {
    registeredRecipes,
    servings: Number.isFinite(servings)
      ? Math.min(20, Math.max(1, Math.round(servings)))
      : 2,
    inventory,
    allergies: cleanStringList(context.allergies, MAX_LIST_ITEMS),
    dislikes: cleanStringList(context.dislikes, MAX_LIST_ITEMS),
    favoriteGenres: cleanStringList(context.favoriteGenres, 10),
    priority: cleanEnum(
      context.priority,
      ["standard", "save", "quick", "nutrition"],
      "standard",
    ),
    spice: cleanEnum(context.spice, ["standard", "mild", "spicy"], "standard"),
    taste: cleanEnum(
      context.taste,
      ["standard", "light", "rich", "sweet", "sour"],
      "standard",
    ),
  };
}

function sanitizeHistory(value: unknown): HistoryItem[] {
  if (!Array.isArray(value)) return [];
  return value.slice(-MAX_HISTORY_ITEMS).flatMap((rawItem) => {
    const item = asObject(rawItem);
    const role = item.role === "assistant" ? "assistant" : "user";
    const text = cleanText(item.text, MAX_MESSAGE_LENGTH);
    return text ? [{ role, text } as HistoryItem] : [];
  });
}

async function fetchWithTimeout(
  url: string,
  init: RequestInit,
  timeoutMs: number,
): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

async function verifyUser(
  supabaseUrl: string,
  serviceRoleKey: string,
  accessToken: string,
): Promise<string | null> {
  const response = await fetchWithTimeout(`${supabaseUrl}/auth/v1/user`, {
    method: "GET",
    headers: {
      "apikey": serviceRoleKey,
      "Authorization": `Bearer ${accessToken}`,
    },
  }, 10_000);
  if (!response.ok) return null;
  const user = asObject(await response.json().catch(() => null));
  return typeof user.id === "string" && user.id ? user.id : null;
}

async function consumeQuota(
  supabaseUrl: string,
  serviceRoleKey: string,
  userId: string,
): Promise<{ allowed: boolean; remaining: number } | null> {
  const response = await fetchWithTimeout(
    `${supabaseUrl}/rest/v1/rpc/consume_ai_quota`,
    {
      method: "POST",
      headers: {
        "apikey": serviceRoleKey,
        "Authorization": `Bearer ${serviceRoleKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ p_user_id: userId, p_limit: DAILY_LIMIT }),
    },
    10_000,
  );
  if (!response.ok) return null;
  const data = await response.json().catch(() => null);
  const row = Array.isArray(data) ? asObject(data[0]) : asObject(data);
  if (typeof row.allowed !== "boolean") return null;
  const remaining = Number(row.remaining);
  return {
    allowed: row.allowed,
    remaining: Number.isFinite(remaining)
      ? Math.max(0, Math.floor(remaining))
      : 0,
  };
}

function buildPrompt(message: string, context: AiContext): string {
  return [
    "ユーザーの質問:",
    message,
    "",
    "料理提案に使ってよい情報（JSON）:",
    JSON.stringify(context),
    "",
    "registeredRecipesはアプリに登録済みの料理候補です。登録済みレシピを優先し、登録外の料理をデータベースに存在するように言わないでください。AIが考えた料理は『AI生成（登録レシピではありません）』と明示してください。栄養値はAI推定値と明記し、公的資料由来のように言わないでください。アレルゲンが不明な加工品・調味料は不明と明記し、安全性を保証しないでください。回答は、提案理由を短く示し、料理名、材料、不足材料、手順を分かりやすくまとめてください。",
  ].join("\n");
}

Deno.serve(async (req: Request): Promise<Response> => {
  const origin = req.headers.get("Origin");
  if (!isAllowedOrigin(origin)) {
    return errorResponse(req, 403, "origin_not_allowed", "この場所からは利用できません。");
  }
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders(req) });
  }
  if (req.method !== "POST") {
    return errorResponse(req, 405, "method_not_allowed", "送信方法が正しくありません。");
  }

  const authorization = req.headers.get("Authorization") || "";
  const accessToken = authorization.startsWith("Bearer ")
    ? authorization.slice("Bearer ".length).trim()
    : "";
  if (!accessToken) {
    return errorResponse(req, 401, "login_required", "AIシェフを使うにはログインしてください。");
  }

  const supabaseUrl = (Deno.env.get("SUPABASE_URL") || "").replace(/\/+$/, "");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!supabaseUrl || !serviceRoleKey) {
    return errorResponse(
      req,
      503,
      "server_not_configured",
      "AIシェフのサーバー設定がまだ完了していません。",
    );
  }

  const geminiApiKey = Deno.env.get("GEMINI_API_KEY") || "";
  if (!geminiApiKey) {
    return errorResponse(
      req,
      503,
      "ai_not_configured",
      "AIシェフはまだ設定中です。GEMINI_API_KEYの設定が必要です。",
    );
  }

  const contentLength = Number(req.headers.get("Content-Length") || 0);
  if (Number.isFinite(contentLength) && contentLength > MAX_BODY_BYTES) {
    return errorResponse(req, 413, "request_too_large", "質問が長すぎます。短くして送ってください。");
  }

  let rawBody = "";
  try {
    rawBody = await req.text();
  } catch {
    return errorResponse(req, 400, "invalid_request", "質問を読み取れませんでした。");
  }
  if (new TextEncoder().encode(rawBody).byteLength > MAX_BODY_BYTES) {
    return errorResponse(req, 413, "request_too_large", "質問が長すぎます。短くして送ってください。");
  }

  let payload: JsonObject;
  try {
    payload = asObject(JSON.parse(rawBody || "{}"));
  } catch {
    return errorResponse(req, 400, "invalid_request", "質問の形が正しくありません。");
  }

  const message = cleanText(payload.message, MAX_MESSAGE_LENGTH + 1);
  if (!message) {
    return errorResponse(req, 400, "message_required", "質問を入力してください。");
  }
  if (message.length > MAX_MESSAGE_LENGTH) {
    return errorResponse(req, 413, "message_too_long", "質問は1000文字以内で送ってください。");
  }

  const context = sanitizeContext(payload.context);
  const history = sanitizeHistory(payload.history);

  let userId: string | null = null;
  try {
    userId = await verifyUser(supabaseUrl, serviceRoleKey, accessToken);
  } catch {
    return errorResponse(req, 502, "auth_unavailable", "ログイン確認ができませんでした。少し待って試してください。");
  }
  if (!userId) {
    return errorResponse(req, 401, "login_required", "ログインの有効期限が切れています。もう一度ログインしてください。");
  }

  let quota: { allowed: boolean; remaining: number } | null = null;
  try {
    quota = await consumeQuota(supabaseUrl, serviceRoleKey, userId);
  } catch {
    quota = null;
  }
  if (!quota) {
    return errorResponse(req, 503, "quota_unavailable", "AIシェフの利用回数を確認できませんでした。少し待って試してください。");
  }
  if (!quota.allowed) {
    return jsonResponse(req, 429, {
      code: "daily_limit",
      message: `今日のAIシェフ利用上限（${DAILY_LIMIT}回）に達しました。明日また使えます。`,
      remaining: 0,
      limit: DAILY_LIMIT,
    });
  }

  const requestedModel = cleanText(Deno.env.get("GEMINI_MODEL"), 80);
  const model = /^[A-Za-z0-9._-]+$/.test(requestedModel)
    ? requestedModel
    : DEFAULT_MODEL;

  const contents = [
    ...history.map((item) => ({
      role: item.role === "assistant" ? "model" : "user",
      parts: [{ text: item.text }],
    })),
    {
      role: "user",
      parts: [{ text: buildPrompt(message, context) }, ...((payload.image && typeof payload.image === "object" && ["image/jpeg","image/png","image/webp"].includes(String((payload.image as JsonObject).mime)) && typeof (payload.image as JsonObject).data === "string" && String((payload.image as JsonObject).data).length < 3000000) ? [{ inlineData: { mimeType: String((payload.image as JsonObject).mime), data: String((payload.image as JsonObject).data) } }] : [])],
    },
  ];

  let geminiResponse: Response;
  try {
    geminiResponse = await fetchWithTimeout(
      `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:generateContent`,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-goog-api-key": geminiApiKey,
        },
        body: JSON.stringify({
          systemInstruction: {
            parts: [{
              text: [
                "あなたはCULMIOの料理専門AIシェフです。汎用チャットではありません。日本語で簡潔に答えてください。",
                "扱ってよいのは、献立、レシピ、材料・代用、食材の保存、期限、買い物、栄養の目安、調理手順、写真の食材候補の推測だけです。写真がある場合は食材候補を推測として示してください。",
                "料理と関係ない質問、一般知識、ニュース、プログラミング、恋愛、人生相談、医療相談などには内容へ答えず、「料理専門AIなので、その質問には答えられません。献立・レシピ・材料代用・保存・期限・買い物・栄養・調理手順について聞いてください。」とだけ短く返してください。",
                "料理に関係するか曖昧な場合は、料理の相談として扱える範囲だけに答え、関係ない部分には触れないでください。",
                "アレルギー食材と苦手な食材は絶対に提案・材料・代用品に含めないでください。加工品や調味料のアレルゲンが不明な場合は『不明』と明記し、非含有・安全と断定せず、商品ラベル・メーカー情報の確認を促してください。食材の安全性を保証しないでください。",
                "期限切れ食材を使う提案は禁止です。期限が近い食材を優先する場合も、状態と表示の確認を促してください。",
                "医療・栄養について断定せず、診断や治療の助言をしないでください。",
                "名前、メール、住所などの個人情報を聞かないでください。入力に含まれていても繰り返さないでください。",
                "提案は最大3件まで。各提案に料理名、短い理由、材料、不足材料、簡単な手順を示してください。1週間献立では曜日ごとに短くまとめてください。",
                "料理を提案する時は、各料理に栄養目安（推定）を必ず含めてください。形式は「栄養目安（推定・1人分）：約○○kcal、たんぱく質○g、食物繊維○g、塩分○g」とし、推定であることを明記してください。分からない場合は無理に数値を作らず不明と書いてください。",
                "分からないことは分からないと言い、材料や手順を危険な形で作らないでください。登録レシピとAIオリジナルを区別し、登録データと矛盾する場合は登録データを優先して矛盾を隠さないでください。不明な調理時間・保存期間を断定しないでください。存在しない出典・食品番号を作らないでください。推定栄養を公的データとして扱わないでください。不明なアレルゲンを非含有と判断せず、食物アレルギーの安全を保証しないでください。根拠のない加熱温度を表示しないでください。allergenUnknownModeがexcludeの場合はアレルゲン不明の材料を含む提案を避けてください。",
              ].join("\n"),
            }],
          },
          contents,
          generationConfig: {
            temperature: 0.4,
            maxOutputTokens: 1200,
          },
        }),
      },
      25_000,
    );
  } catch {
    return errorResponse(req, 504, "ai_timeout", "AIシェフの回答が間に合いませんでした。少し待って試してください。");
  }

  if (!geminiResponse.ok) {
    // Gemini側の詳細やキーは返さない。
    const status = geminiResponse.status === 429 ? 429 : 502;
    return errorResponse(
      req,
      status,
      status === 429 ? "ai_rate_limited" : "ai_unavailable_" + geminiResponse.status,
      status === 429
        ? "AIシェフが混み合っています。少し待って試してください。"
        : "AIシェフが答えられませんでした。少し待って試してください。",
    );
  }

  const data = asObject(await geminiResponse.json().catch(() => null));
  const candidates = Array.isArray(data.candidates) ? data.candidates : [];
  const firstCandidate = asObject(candidates[0]);
  const content = asObject(firstCandidate.content);
  const parts = Array.isArray(content.parts) ? content.parts : [];
  const answer = parts
    .map((part) => cleanText(asObject(part).text, MAX_OUTPUT_CHARS))
    .filter(Boolean)
    .join("\n")
    .slice(0, MAX_OUTPUT_CHARS)
    .trim();

  if (!answer) {
    return errorResponse(req, 502, "ai_empty", "AIシェフが答えられませんでした。質問を変えて試してください。");
  }

  return jsonResponse(req, 200, {
    answer,
    remaining: quota.remaining,
    limit: DAILY_LIMIT,
  });
});
