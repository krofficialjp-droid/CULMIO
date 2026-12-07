const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const RESEND_API_KEY = Deno.env.get("RESEND_API_KEY") || "";
const SUPPORT_TO = "kr.official.jp@gmail.com";
const ALLOWED_ORIGINS = new Set([
  "https://krofficialjp-droid.github.io",
  "http://localhost:8000",
  "http://127.0.0.1:8000",
]);

function corsHeaders(req: Request) {
  const origin = req.headers.get("origin") || "";
  return {
    "Access-Control-Allow-Origin": ALLOWED_ORIGINS.has(origin) ? origin : "https://krofficialjp-droid.github.io",
    "Access-Control-Allow-Headers": "authorization, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Content-Type": "application/json",
  };
}


async function fetchWithTimeout(url: string, init: RequestInit = {}, timeoutMs = 10000): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try { return await fetch(url, { ...init, signal: controller.signal }); }
  finally { clearTimeout(timer); }
}

Deno.serve(async (req) => {
  const headers = corsHeaders(req);
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  if (req.method !== "POST") return new Response(JSON.stringify({ error: "method" }), { status: 405, headers });

  // Auth first: unauthenticated callers must not learn configuration state.
  const auth = req.headers.get("authorization") || "";
  if (!auth.startsWith("Bearer ")) {
    return new Response(JSON.stringify({ error: "unauthorized" }), { status: 401, headers });
  }
  const userRes = await fetchWithTimeout(`${SUPABASE_URL}/auth/v1/user`, {
    headers: { Authorization: auth, apikey: SERVICE_ROLE_KEY },
  });
  if (!userRes.ok) return new Response(JSON.stringify({ error: "unauthorized" }), { status: 401, headers });
  const user = await userRes.json();

  if (!RESEND_API_KEY) return new Response(JSON.stringify({ error: "email_not_configured" }), { status: 503, headers });

  let messageId = "";
  try { messageId = String((await req.json())?.message_id || ""); } catch { /* ignore */ }
  if (!/^[0-9a-f-]{36}$/i.test(messageId)) {
    return new Response(JSON.stringify({ error: "bad_message" }), { status: 400, headers });
  }

  const msgRes = await fetchWithTimeout(
    `${SUPABASE_URL}/rest/v1/support_messages?id=eq.${messageId}&select=id,user_id,kind,body,app_version,app_build,created_at,emailed_at`,
    { headers: { apikey: SERVICE_ROLE_KEY, Authorization: `Bearer ${SERVICE_ROLE_KEY}` } },
  );
  const rows = msgRes.ok ? await msgRes.json() : [];
  const msg = rows[0];
  if (!msg || msg.user_id !== user.id) {
    return new Response(JSON.stringify({ error: "not_found" }), { status: 404, headers });
  }
  if (msg.emailed_at) return new Response(JSON.stringify({ ok: true, already: true }), { headers });

  const text = [
    `種類: ${msg.kind}`,
    `送信者: ${user.email || "(不明)"}`,
    `バージョン: ${msg.app_version || "-"} / ${msg.app_build || "-"}`,
    "",
    String(msg.body || ""),
  ].join("\n");

  const mailRes = await fetchWithTimeout("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: `Bearer ${RESEND_API_KEY}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      from: "CULMIO <onboarding@resend.dev>",
      to: [SUPPORT_TO],
      reply_to: user.email || undefined,
      subject: `[CULMIO] ${msg.kind}`,
      text,
    }),
  });
  if (!mailRes.ok) {
    console.error("support email failed", mailRes.status);
    return new Response(JSON.stringify({ error: "email_failed" }), { status: 502, headers });
  }

  const markRes = await fetchWithTimeout(`${SUPABASE_URL}/rest/v1/support_messages?id=eq.${messageId}`, {
    method: "PATCH",
    headers: {
      apikey: SERVICE_ROLE_KEY,
      Authorization: `Bearer ${SERVICE_ROLE_KEY}`,
      "Content-Type": "application/json",
      Prefer: "return=minimal",
    },
    body: JSON.stringify({ emailed_at: new Date().toISOString() }),
  });
  if (!markRes.ok) {
    // The email was sent but recording it failed; report failure instead of
    // claiming full success, so a retry is a conscious decision.
    console.error("support email sent but not recorded", markRes.status);
    return new Response(JSON.stringify({ error: "email_sent_unrecorded" }), { status: 502, headers });
  }

  return new Response(JSON.stringify({ ok: true }), { headers });
});
