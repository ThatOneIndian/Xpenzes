// send-push: delivers native pushes for Xpenzes (specs/notifications.md P10-P12).
// Called only by the database (pg_net) with the shared secret header x-push-secret.
// Secrets (edge-function secrets, never in git): APNS_KEY_ID, APNS_TEAM_ID, APNS_PRIVATE_KEY,
// FCM_SERVICE_ACCOUNT, PUSH_WEBHOOK_SECRET. SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY are provided
// by the platform and used only to delete dead tokens.
import {
  apnsRequest,
  base64url,
  classifyApns,
  classifyFcm,
  fcmRequest,
  jwtSigningInput,
  type Outcome,
  parseBody,
  pemToDer,
  type PushMessage,
  secretMatches,
} from "./lib.ts";

const env = (k: string) => Deno.env.get(k) ?? "";

// ---- APNs JWT (ES256), reused up to 50 minutes ----------------------------------------------------
let apnsJwt: { token: string; at: number } | null = null;
let apnsKey: CryptoKey | null = null;

async function getApnsJwt(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (apnsJwt && now - apnsJwt.at < 50 * 60) return apnsJwt.token;
  apnsKey ??= await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(env("APNS_PRIVATE_KEY")),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const input = jwtSigningInput({ alg: "ES256", kid: env("APNS_KEY_ID") }, { iss: env("APNS_TEAM_ID"), iat: now });
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, apnsKey, new TextEncoder().encode(input));
  apnsJwt = { token: `${input}.${base64url(new Uint8Array(sig))}`, at: now };
  return apnsJwt.token;
}

// ---- FCM OAuth token (RS256 assertion), reused until shortly before it expires --------------------
let fcmToken: { token: string; exp: number } | null = null;
let fcmAccount: { client_email: string; private_key: string; project_id: string } | null = null;

function account() {
  fcmAccount ??= JSON.parse(env("FCM_SERVICE_ACCOUNT"));
  return fcmAccount!;
}

async function getFcmToken(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (fcmToken && fcmToken.exp - 120 > now) return fcmToken.token;
  const sa = account();
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const input = jwtSigningInput({ alg: "RS256", typ: "JWT" }, {
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  });
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(input));
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: `${input}.${base64url(new Uint8Array(sig))}`,
    }),
  });
  if (!res.ok) throw new Error(`FCM OAuth failed: ${res.status}`);
  const j = await res.json();
  fcmToken = { token: j.access_token, exp: now + Number(j.expires_in ?? 3600) };
  return fcmToken.token;
}

// ---- senders ---------------------------------------------------------------------------------------
async function sendApns(m: PushMessage): Promise<Outcome> {
  const req = apnsRequest(m);
  const res = await fetch(req.url, {
    method: "POST",
    headers: { ...req.headers, authorization: `bearer ${await getApnsJwt()}` },
    body: req.body,
  });
  const text = await res.text();
  const outcome = classifyApns(res.status, text);
  if (outcome !== "ok") console.warn(`apns ${res.status} ${text.slice(0, 200)}`);
  return outcome;
}

async function sendFcm(m: PushMessage): Promise<Outcome> {
  const req = fcmRequest(account().project_id, m);
  const res = await fetch(req.url, {
    method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${await getFcmToken()}` },
    body: req.body,
  });
  const text = await res.text();
  const outcome = classifyFcm(res.status, text);
  if (outcome !== "ok") console.warn(`fcm ${res.status} ${text.slice(0, 200)}`);
  return outcome;
}

async function deleteTokens(tokens: string[]) {
  if (tokens.length === 0) return;
  const list = tokens.map((t) => `"${t.replace(/["\\]/g, "")}"`).join(",");
  const res = await fetch(`${env("SUPABASE_URL")}/rest/v1/push_tokens?token=in.(${encodeURIComponent(list)})`, {
    method: "DELETE",
    headers: {
      apikey: env("SUPABASE_SERVICE_ROLE_KEY"),
      authorization: `Bearer ${env("SUPABASE_SERVICE_ROLE_KEY")}`,
    },
  });
  if (!res.ok) console.warn(`token cleanup failed: ${res.status}`);
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
  if (!secretMatches(req.headers.get("x-push-secret"), env("PUSH_WEBHOOK_SECRET"))) {
    return new Response("unauthorized", { status: 401 });
  }
  let raw: unknown;
  try {
    raw = await req.json();
  } catch {
    return new Response("bad json", { status: 400 });
  }
  const parsed = parseBody(raw);
  if ("error" in parsed) return new Response(parsed.error, { status: 400 });

  const results = await Promise.all(parsed.messages.map(async (m) => {
    try {
      return { m, outcome: m.platform === "ios" ? await sendApns(m) : await sendFcm(m) };
    } catch (e) {
      console.warn(`${m.platform} send failed: ${(e as Error).message}`);
      return { m, outcome: "error" as Outcome };
    }
  }));
  const dead = results.filter((r) => r.outcome === "dead").map((r) => r.m.token);
  await deleteTokens(dead);

  const count = (o: Outcome) => results.filter((r) => r.outcome === o).length;
  return Response.json({ sent: count("ok"), dead: dead.length, failed: count("error") });
});
