// FreeVel · Edge Function "admin-ga"
// Legge Google Analytics 4 (GA Data API) per la sezione Analitiche del pannello admin.
// Risponde SOLO agli account admin (controlla public.am_i_admin con il token di chi chiama).
//
// Secrets da impostare in Supabase → Edge Functions → Secrets:
//   GA_PROPERTY_ID      ID numerico della proprietà GA4 (es. 512345678, NON l'ID "G-…")
//   GA_SERVICE_ACCOUNT  il contenuto completo del file JSON della chiave del service account
//
// Il service account va aggiunto in GA4 → Amministrazione → Gestione accessi alla proprietà come "Visualizzatore".

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const PUBLISHABLE_FALLBACK = "sb_publishable_wSr4GS-PhUb1MbVZZPGv8g_tNSVg-fj";
const EVENTS = [
  "transfer_request", "card_complete", "quick_card_created", "feedback_sent", "quick_feedback",
  "card_pdf_download", "claim_pdf_download", "airline_fit_check", "reminder_added",
];

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });
}

async function isAdmin(auth: string): Promise<boolean> {
  const url = Deno.env.get("SUPABASE_URL")!;
  const key = Deno.env.get("SUPABASE_ANON_KEY") || PUBLISHABLE_FALLBACK;
  const r = await fetch(`${url}/rest/v1/rpc/am_i_admin`, {
    method: "POST",
    headers: { apikey: key, Authorization: auth, "Content-Type": "application/json" },
    body: "{}",
  });
  return r.ok && (await r.json()) === true;
}

// ---------- Google OAuth con il service account (JWT firmato RS256) ----------
let TOKEN: { value: string; exp: number } | null = null;
function b64url(data: ArrayBuffer | string) {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : new Uint8Array(data);
  let s = "";
  bytes.forEach((b) => (s += String.fromCharCode(b)));
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
async function googleToken(sa: { client_email: string; private_key: string }) {
  if (TOKEN && TOKEN.exp > Date.now() + 60_000) return TOKEN.value;
  const now = Math.floor(Date.now() / 1000);
  const head = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claim = b64url(JSON.stringify({
    iss: sa.client_email, scope: "https://www.googleapis.com/auth/analytics.readonly",
    aud: "https://oauth2.googleapis.com/token", iat: now, exp: now + 3600,
  }));
  const pem = sa.private_key.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${head}.${claim}`));
  const r = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${head}.${claim}.${b64url(sig)}` }),
  });
  const j = await r.json();
  if (!r.ok) throw new Error("Google OAuth: " + (j.error_description || j.error || r.status));
  TOKEN = { value: j.access_token, exp: Date.now() + (j.expires_in || 3600) * 1000 };
  return TOKEN.value;
}

type Report = { dimensionHeaders?: { name: string }[]; metricHeaders?: { name: string }[]; rows?: { dimensionValues: { value: string }[]; metricValues: { value: string }[] }[] };
function rows(rep: Report) {
  const d = (rep.dimensionHeaders || []).map((h) => h.name), m = (rep.metricHeaders || []).map((h) => h.name);
  return (rep.rows || []).map((r) => {
    const o: Record<string, string | number> = {};
    r.dimensionValues.forEach((v, i) => (o[d[i]] = v.value));
    r.metricValues.forEach((v, i) => (o[m[i]] = Number(v.value)));
    return o;
  });
}

// Piccola cache: il pannello si aggiorna ogni minuto, GA ha quote giornaliere
const CACHE = new Map<number, { at: number; data: unknown }>();

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    const auth = req.headers.get("Authorization") || "";
    if (!auth || !(await isAdmin(auth))) return json({ error: "not_allowed" }, 403);

    const prop = (Deno.env.get("GA_PROPERTY_ID") || "").replace(/\D/g, "");
    const raw = Deno.env.get("GA_SERVICE_ACCOUNT") || "";
    if (!prop || !raw) return json({ error: "not_configured" }, 200);

    let weeks = 12;
    try { weeks = Math.min(52, Math.max(4, Number((await req.json()).weeks) || 12)); } catch (_) { /* default */ }
    const hit = CACHE.get(weeks);
    if (hit && Date.now() - hit.at < 5 * 60_000) {
      return json({ ...(hit.data as object), realtime: await realtime(prop, raw).catch(() => null), cached: true });
    }

    const token = await googleToken(JSON.parse(raw));
    const range = [{ startDate: `${weeks * 7 + 6}daysAgo`, endDate: "today" }];
    const week = { name: "isoYearIsoWeek" };
    const body = {
      requests: [
        { dateRanges: range, dimensions: [week],
          metrics: ["activeUsers", "newUsers", "sessions", "screenPageViews", "engagementRate", "averageSessionDuration", "engagedSessions"].map((name) => ({ name })),
          limit: 100 },
        { dateRanges: range, dimensions: [week, { name: "eventName" }], metrics: [{ name: "eventCount" }],
          dimensionFilter: { filter: { fieldName: "eventName", inListFilter: { values: EVENTS } } }, limit: 1000 },
        { dateRanges: range, dimensions: [{ name: "sessionDefaultChannelGroup" }], metrics: [{ name: "sessions" }],
          orderBys: [{ metric: { metricName: "sessions" }, desc: true }], limit: 8 },
        { dateRanges: range, dimensions: [{ name: "pagePath" }], metrics: [{ name: "screenPageViews" }],
          orderBys: [{ metric: { metricName: "screenPageViews" }, desc: true }], limit: 8 },
        { dateRanges: range, dimensions: [{ name: "deviceCategory" }], metrics: [{ name: "activeUsers" }],
          orderBys: [{ metric: { metricName: "activeUsers" }, desc: true }], limit: 5 },
      ],
    };
    const r = await fetch(`https://analyticsdata.googleapis.com/v1beta/properties/${prop}:batchRunReports`, {
      method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" }, body: JSON.stringify(body),
    });
    const j = await r.json();
    if (!r.ok) return json({ error: "ga_error", message: j.error?.message || String(r.status) }, 200);
    const [weekly, events, channels, pages, devices] = (j.reports || []).map(rows);
    const data = { weekly, events, channels, pages, devices, weeks };
    CACHE.set(weeks, { at: Date.now(), data });
    return json({ ...data, realtime: await realtime(prop, raw).catch(() => null) });
  } catch (e) {
    return json({ error: "server_error", message: String((e as Error).message || e) }, 200);
  }
});

// Utenti attivi negli ultimi 30 minuti (API Realtime di GA4)
async function realtime(prop: string, raw: string) {
  const token = await googleToken(JSON.parse(raw));
  const r = await fetch(`https://analyticsdata.googleapis.com/v1beta/properties/${prop}:runRealtimeReport`, {
    method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({ metrics: [{ name: "activeUsers" }] }),
  });
  if (!r.ok) return null;
  const rr = rows(await r.json());
  return rr.length ? Number(rr[0].activeUsers) : 0;
}
