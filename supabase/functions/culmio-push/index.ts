// PHASE G-12: web-push is loaded lazily. A static top-level import made the
// whole function fail with BOOT_ERROR in environments that cannot fetch npm
// packages, including auth/config requests that never send a notification.
type WebPushModule = {
  setVapidDetails: (subject: string, publicKey: string, privateKey: string) => void;
  sendNotification: (subscription: unknown, payload: string, options: unknown) => Promise<unknown>;
};
let webpushModule: WebPushModule | null = null;
async function loadWebPush(): Promise<WebPushModule> {
  if (!webpushModule) {
    const mod = await import("npm:web-push@3.6.7");
    webpushModule = (mod.default || mod) as WebPushModule;
  }
  return webpushModule;
}

const allowedOrigins = new Set([
  "https://krofficialjp-droid.github.io",
  "http://localhost:8000",
  "http://127.0.0.1:8000",
]);

function corsHeaders(request: Request): HeadersInit {
  const origin = request.headers.get("origin") || "";
  return {
    "Access-Control-Allow-Origin": allowedOrigins.has(origin)
      ? origin
      : "https://krofficialjp-droid.github.io",
    "Access-Control-Allow-Headers":
      "authorization, apikey, content-type, x-culmio-cron-secret",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Content-Type": "application/json; charset=utf-8",
    "Vary": "Origin",
  };
}

function json(request: Request, body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: corsHeaders(request),
  });
}

const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const publishableKey = Deno.env.get("SUPABASE_ANON_KEY") || "";

async function rest(path: string, init: RequestInit = {}): Promise<unknown> {
  const response = await fetch(`${supabaseUrl}/rest/v1/${path}`, {
    ...init,
    headers: {
      apikey: serviceRoleKey,
      Authorization: `Bearer ${serviceRoleKey}`,
      "Content-Type": "application/json",
      ...(init.headers || {}),
    },
  });
  const text = await response.text();
  if (!response.ok) {
    throw new Error(`database request failed (${response.status})`);
  }
  return text ? JSON.parse(text) : null;
}

async function authenticatedUser(request: Request): Promise<{ id: string } | null> {
  const authorization = request.headers.get("authorization") || "";
  if (!authorization.startsWith("Bearer ")) return null;
  const response = await fetch(`${supabaseUrl}/auth/v1/user`, {
    headers: {
      apikey: publishableKey || serviceRoleKey,
      Authorization: authorization,
    },
  });
  if (!response.ok) return null;
  const user = await response.json();
  return user && typeof user.id === "string" ? user : null;
}

function vapidReady(): boolean {
  return Boolean(
    Deno.env.get("VAPID_PUBLIC_KEY") &&
      Deno.env.get("VAPID_PRIVATE_KEY") &&
      Deno.env.get("VAPID_SUBJECT"),
  );
}

async function configureWebPush(): Promise<WebPushModule> {
  const webpush = await loadWebPush();
  webpush.setVapidDetails(
    Deno.env.get("VAPID_SUBJECT") || "",
    Deno.env.get("VAPID_PUBLIC_KEY") || "",
    Deno.env.get("VAPID_PRIVATE_KEY") || "",
  );
  return webpush;
}

type Subscription = {
  id: string;
  user_id: string;
  endpoint: string;
  p256dh: string;
  auth: string;
};

async function sendToSubscription(
  subscription: Subscription,
  payload: Record<string, string>,
): Promise<{ ok: boolean; status: number; message: string }> {
  try {
    const webpush = await configureWebPush();
    await webpush.sendNotification(
      {
        endpoint: subscription.endpoint,
        keys: { p256dh: subscription.p256dh, auth: subscription.auth },
      },
      JSON.stringify(payload),
      { TTL: 60 * 60 * 12 },
    );
    return { ok: true, status: 201, message: "" };
  } catch (error) {
    const status = Number((error as { statusCode?: number }).statusCode || 0);
    const rawMessage = error instanceof Error ? error.message : String(error);
    const message = rawMessage
      .replace(/https?:\/\/\S+/g, "[endpoint]")
      .slice(0, 300);
    console.error("push send failed", { status, message });
    if (status === 404 || status === 410) {
      await rest(`push_subscriptions?id=eq.${encodeURIComponent(subscription.id)}`, {
        method: "DELETE",
        headers: { Prefer: "return=minimal" },
      }).catch(() => null);
    }
    return { ok: false, status, message };
  }
}

function japanDate(offsetDays = 0): string {
  const now = new Date(Date.now() + offsetDays * 86400000);
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "Asia/Tokyo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
}

async function dailyNotifications(): Promise<{ sent: number; skipped: number }> {
  await configureWebPush();
  const today = japanDate(0);
  const tomorrow = japanDate(1);
  const subscriptions = await rest(
    "push_subscriptions?select=id,user_id,endpoint,p256dh,auth&enabled=eq.true&limit=1000",
  ) as Subscription[];
  if (!Array.isArray(subscriptions) || !subscriptions.length) {
    return { sent: 0, skipped: 0 };
  }
  const userIds = [...new Set(subscriptions.map((item) => item.user_id))];
  const inList = userIds.map(encodeURIComponent).join(",");
  const [snapshots, memberships] = await Promise.all([
    rest(
      `personal_data_snapshots?select=user_id,data&user_id=in.(${inList})&limit=1000`,
    ) as Promise<Array<{ user_id: string; data: Record<string, unknown> }>>,
    rest(
      `group_members?select=group_id,user_id&user_id=in.(${inList})&limit=1000`,
    ) as Promise<Array<{ group_id: string; user_id: string }>>,
  ]);
  const groupIds = [...new Set((memberships || []).map((item) => item.group_id))];
  let groupInventory: Array<Record<string, unknown>> = [];
  let groupMenu: Array<Record<string, unknown>> = [];
  if (groupIds.length) {
    const groups = groupIds.map(encodeURIComponent).join(",");
    [groupInventory, groupMenu] = await Promise.all([
      rest(
        `group_inventory_items?select=group_id,ingredient_name,expiry_date&group_id=in.(${groups})&expiry_date=gte.${today}&expiry_date=lte.${tomorrow}&limit=1000`,
      ) as Promise<Array<Record<string, unknown>>>,
      rest(
        `menu_items?select=group_id,dish_name,menu_date&group_id=in.(${groups})&menu_date=eq.${today}&limit=1000`,
      ) as Promise<Array<Record<string, unknown>>>,
    ]);
  }
  const snapshotByUser = new Map(
    (snapshots || []).map((row) => [row.user_id, row.data || {}]),
  );
  const groupsByUser = new Map<string, Set<string>>();
  (memberships || []).forEach((row) => {
    if (!groupsByUser.has(row.user_id)) groupsByUser.set(row.user_id, new Set());
    groupsByUser.get(row.user_id)?.add(row.group_id);
  });

  let sent = 0;
  let skipped = 0;
  for (const subscription of subscriptions) {
    const data = snapshotByUser.get(subscription.user_id) || {};
    const preferences = (data.preferences || {}) as Record<string, unknown>;
    const settings = (preferences.notificationSettings || {}) as Record<
      string,
      unknown
    >;
    if (preferences.notifications === false) {
      skipped++;
      continue;
    }
    const messages: Array<{ key: string; title: string; body: string }> = [];
    if (settings.expiry !== false) {
      const personal = Array.isArray(data.inventory) ? data.inventory : [];
      const names = personal
        .filter((item) => {
          const row = item as Record<string, unknown>;
          return typeof row.expiryDate === "string" &&
            row.expiryDate >= today && row.expiryDate <= tomorrow;
        })
        .map((item) =>
          String((item as Record<string, unknown>).ingredientId || "食材")
            .replace(/-/g, " ")
        );
      const userGroups = groupsByUser.get(subscription.user_id) || new Set();
      (groupInventory || [])
        .filter((row) => userGroups.has(String(row.group_id)))
        .forEach((row) => names.push(String(row.ingredient_name || "食材")));
      const unique = [...new Set(names)].slice(0, 5);
      if (unique.length) {
        messages.push({
          key: `${today}-expiry`,
          title: "CULMIO 期限のお知らせ",
          body: `${unique.join("、")}の期限が近づいています。`,
        });
      }
    }
    if (settings.menu !== false) {
      const personalMenu = Array.isArray(data.menu) ? data.menu : [];
      const names = personalMenu
        .filter((item) =>
          (item as Record<string, unknown>).dateKey === today
        )
        .map((item) => String((item as Record<string, unknown>).name || "献立"));
      const userGroups = groupsByUser.get(subscription.user_id) || new Set();
      (groupMenu || [])
        .filter((row) => userGroups.has(String(row.group_id)))
        .forEach((row) => names.push(String(row.dish_name || "献立")));
      const unique = [...new Set(names)].slice(0, 5);
      if (unique.length) {
        messages.push({
          key: `${today}-menu`,
          title: "CULMIO 今日の献立",
          body: unique.join("、"),
        });
      }
    }
    for (const message of messages) {
      const claim = await fetch(`${supabaseUrl}/rest/v1/push_deliveries`, {
        method: "POST",
        headers: {
          apikey: serviceRoleKey,
          Authorization: `Bearer ${serviceRoleKey}`,
          "Content-Type": "application/json",
          Prefer: "return=minimal",
        },
        body: JSON.stringify({
          subscription_id: subscription.id,
          dedupe_key: message.key,
        }),
      });
      if (!claim.ok) {
        skipped++;
        continue;
      }
      const result = await sendToSubscription(subscription, {
        title: message.title,
        body: message.body,
        tag: message.key,
        url: "./",
      });
      const ok = result.ok;
      if (ok) {
        sent++;
      } else {
        skipped++;
        await rest(
          `push_deliveries?subscription_id=eq.${
            encodeURIComponent(subscription.id)
          }&dedupe_key=eq.${encodeURIComponent(message.key)}`,
          { method: "DELETE", headers: { Prefer: "return=minimal" } },
        ).catch(() => null);
      }
    }
  }
  return { sent, skipped };
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders(request) });
  }
  if (request.method !== "POST") return json(request, { error: "method" }, 405);
  let body: { action?: string } = {};
  try {
    body = await request.json();
  } catch (_) {
    return json(request, { error: "invalid json" }, 400);
  }
  try {
    if (body.action === "daily") {
      const cronSecret = Deno.env.get("CRON_SECRET") || "";
      const supplied = request.headers.get("x-culmio-cron-secret") || "";
      const apiKey = request.headers.get("apikey") || "";
      if (
        !(cronSecret && supplied === cronSecret) &&
        !(serviceRoleKey && apiKey === serviceRoleKey)
      ) {
        return json(request, { error: "unauthorized" }, 401);
      }
      if (!vapidReady()) return json(request, { error: "push not configured" }, 503);
      try { await configureWebPush(); } catch { return json(request, { error: "push_unavailable" }, 503); }
      return json(request, await dailyNotifications());
    }

    const user = await authenticatedUser(request);
    if (!user) return json(request, { error: "login required" }, 401);
    if (body.action === "config") {
      if (!vapidReady()) return json(request, { error: "push not configured" }, 503);
      return json(request, { publicKey: Deno.env.get("VAPID_PUBLIC_KEY") });
    }
    if (body.action === "test") {
      if (!vapidReady()) return json(request, { error: "push not configured" }, 503);
      try { await configureWebPush(); } catch { return json(request, { error: "push_unavailable" }, 503); }
      const subscriptions = await rest(
        `push_subscriptions?select=id,user_id,endpoint,p256dh,auth&enabled=eq.true&user_id=eq.${
          encodeURIComponent(user.id)
        }&limit=20`,
      ) as Subscription[];
      let sent = 0;
      const failures: Array<{ status: number; message: string }> = [];
      for (const subscription of subscriptions || []) {
        const result = await sendToSubscription(subscription, {
          title: "CULMIO テスト通知",
          body: "プッシュ通知が届きました。",
          tag: "culmio-test",
          url: "./",
        });
        if (result.ok) sent++;
        else failures.push({ status: result.status, message: result.message });
      }
      return json(request, {
        sent,
        subscriptions: (subscriptions || []).length,
        failures,
      });
    }
    return json(request, { error: "unknown action" }, 400);
  } catch (_) {
    return json(request, { error: "push request failed" }, 500);
  }
});
