// Pure helpers for send-push (specs/notifications.md P10-P12). No network or env access here, so
// lib_test.ts can test them with `deno test`.
import { p256 } from "npm:@noble/curves@1.9.7/nist";

export const APNS_TOPIC = "com.hoshizora.xpenzes.app";
export const MAX_MESSAGES = 500;

export type Platform = "ios" | "android";

export interface PushMessage {
  token: string;
  platform: Platform;
  apns_env: "sandbox" | "production" | null;
  title: string;
  body: string;
  data: Record<string, string>;
  thread_id: string;
}

export type Outcome = "ok" | "dead" | "error";

// ---- request body -------------------------------------------------------------------------------

/** Parses and checks the POST body. Returns the messages, or an error string. */
export function parseBody(raw: unknown): { messages: PushMessage[] } | { error: string } {
  if (!raw || typeof raw !== "object" || !Array.isArray((raw as { messages?: unknown }).messages)) {
    return { error: "messages must be an array" };
  }
  const list = (raw as { messages: unknown[] }).messages;
  if (list.length > MAX_MESSAGES) return { error: `at most ${MAX_MESSAGES} messages` };
  const out: PushMessage[] = [];
  for (const m of list) {
    if (!m || typeof m !== "object") return { error: "message must be an object" };
    const r = m as Record<string, unknown>;
    if (typeof r.token !== "string" || r.token.length === 0) return { error: "token missing" };
    if (r.platform !== "ios" && r.platform !== "android") return { error: "bad platform" };
    if (r.platform === "ios" && r.apns_env !== "sandbox" && r.apns_env !== "production") {
      return { error: "bad apns_env" };
    }
    if (typeof r.body !== "string" || r.body.length === 0) return { error: "body missing" };
    const data: Record<string, string> = {};
    if (r.data && typeof r.data === "object" && !Array.isArray(r.data)) {
      for (const [k, v] of Object.entries(r.data as Record<string, unknown>)) {
        if (k === "aps") continue; // never let data overwrite the APNs dictionary
        data[k] = v === null || v === undefined ? "" : String(v);
      }
    }
    out.push({
      token: r.token,
      platform: r.platform,
      apns_env: r.platform === "ios" ? (r.apns_env as "sandbox" | "production") : null,
      title: typeof r.title === "string" && r.title.length > 0 ? r.title : "Xpenzes",
      body: r.body,
      data,
      thread_id: typeof r.thread_id === "string" && r.thread_id.length > 0 ? r.thread_id : "xpenzes",
    });
  }
  return { messages: out };
}

/** Constant-time string comparison for the shared secret. */
export function secretMatches(given: string | null, expected: string | undefined): boolean {
  if (!given || !expected) return false;
  const a = new TextEncoder().encode(given);
  const b = new TextEncoder().encode(expected);
  let diff = a.length ^ b.length;
  for (let i = 0; i < Math.max(a.length, b.length); i++) diff |= (a[i] ?? 0) ^ (b[i] ?? 0);
  return diff === 0;
}

// ---- encoding -------------------------------------------------------------------------------------

export function base64url(bytes: Uint8Array | string): string {
  const b = typeof bytes === "string" ? new TextEncoder().encode(bytes) : bytes;
  let bin = "";
  for (const x of b) bin += String.fromCharCode(x);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** PKCS#8 PEM ("-----BEGIN PRIVATE KEY-----") to DER bytes. Accepts literal "\n" escapes. */
export function pemToDer(pem: string): Uint8Array<ArrayBuffer> {
  const b64 = pem
    .replace(/\\n/g, "\n")
    .replace(/-----BEGIN [A-Z ]+-----/, "")
    .replace(/-----END [A-Z ]+-----/, "")
    .replace(/\s+/g, "");
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** header.payload of a JWT (unsigned). */
export function jwtSigningInput(header: object, payload: object): string {
  return `${base64url(JSON.stringify(header))}.${base64url(JSON.stringify(payload))}`;
}

// ---- APNs -----------------------------------------------------------------------------------------

/**
 * Apple answers 429 TooManyProviderTokenUpdates when the provider token changes more than about once
 * every 20 minutes, and rejects tokens older than 60. Edge isolates live for about a minute and can't
 * share memory, so every isolate must build the same token: `iat` is the start of a 40-minute window
 * and the ECDSA signature is deterministic (RFC 6979; WebCrypto's is random).
 */
export const APNS_TOKEN_WINDOW_S = 40 * 60;

export async function apnsProviderToken(pem: string, keyId: string, teamId: string, nowS: number): Promise<string> {
  // Extractable only to read the private scalar; it never leaves this function.
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(pem),
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign"],
  );
  const { d } = await crypto.subtle.exportKey("jwk", key);
  const secret = Uint8Array.from(atob(d!.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
  const iat = Math.floor(nowS / APNS_TOKEN_WINDOW_S) * APNS_TOKEN_WINDOW_S;
  const input = jwtSigningInput({ alg: "ES256", kid: keyId }, { iss: teamId, iat });
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(input)));
  return `${input}.${base64url(p256.sign(hash, secret, { prehash: false }).toCompactRawBytes())}`;
}

export function apnsHost(env: "sandbox" | "production"): string {
  return env === "production" ? "https://api.push.apple.com" : "https://api.sandbox.push.apple.com";
}

export function apnsRequest(m: PushMessage): { url: string; headers: Record<string, string>; body: string } {
  const payload: Record<string, unknown> = {
    ...m.data,
    aps: {
      alert: { title: m.title, body: m.body },
      sound: "default",
      "thread-id": m.thread_id,
    },
  };
  return {
    url: `${apnsHost(m.apns_env ?? "production")}/3/device/${m.token}`,
    headers: {
      "apns-topic": APNS_TOPIC,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "content-type": "application/json",
    },
    body: JSON.stringify(payload),
  };
}

/** P12: 410, or 400 with BadDeviceToken / DeviceTokenNotForTopic, means the token is dead. */
export function classifyApns(status: number, body: string): Outcome {
  if (status === 200) return "ok";
  if (status === 410) return "dead";
  if (status === 400) {
    let reason = "";
    try {
      reason = JSON.parse(body)?.reason ?? "";
    } catch { /* not JSON */ }
    if (reason === "BadDeviceToken" || reason === "DeviceTokenNotForTopic") return "dead";
  }
  return "error";
}

// ---- FCM ------------------------------------------------------------------------------------------

export function fcmRequest(projectId: string, m: PushMessage): { url: string; body: string } {
  return {
    url: `https://fcm.googleapis.com/v1/projects/${encodeURIComponent(projectId)}/messages:send`,
    body: JSON.stringify({
      message: {
        token: m.token,
        notification: { title: m.title, body: m.body },
        data: m.data,
        android: {
          priority: "high",
          notification: { channel_id: "default", tag: m.thread_id, sound: "default" },
        },
      },
    }),
  };
}

/** P12: 404 UNREGISTERED, or 400 INVALID_ARGUMENT about the token, means the token is dead. */
export function classifyFcm(status: number, body: string): Outcome {
  if (status === 200) return "ok";
  let err: { status?: string; message?: string; details?: Array<Record<string, unknown>> } = {};
  try {
    err = JSON.parse(body)?.error ?? {};
  } catch { /* not JSON */ }
  const codes = (err.details ?? []).map((d) => String(d.errorCode ?? ""));
  if (status === 404 || err.status === "NOT_FOUND" || codes.includes("UNREGISTERED")) return "dead";
  if (status === 400 && err.status === "INVALID_ARGUMENT" && /registration token|token/i.test(err.message ?? "")) {
    return "dead";
  }
  return "error";
}
