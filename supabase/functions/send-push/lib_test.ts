// deno test supabase/functions/send-push/lib_test.ts
import { assertEquals } from "jsr:@std/assert@1";
import {
  APNS_TOKEN_WINDOW_S,
  apnsProviderToken,
  apnsRequest,
  base64url,
  classifyApns,
  classifyFcm,
  fcmRequest,
  MAX_MESSAGES,
  parseBody,
  pemToDer,
  type PushMessage,
  secretMatches,
} from "./lib.ts";

const ios: PushMessage = {
  token: "ab".repeat(32),
  platform: "ios",
  apns_env: "sandbox",
  title: "New Expense",
  body: 'Bob added "Tea"',
  data: { type: "expense", notification_id: "7", group_id: "g" },
  thread_id: "g",
};

Deno.test("parseBody accepts a valid batch and fills defaults", () => {
  const r = parseBody({
    messages: [
      { token: "t".repeat(30), platform: "android", apns_env: "production", body: "hi", data: { n: 5, x: null } },
    ],
  });
  if ("error" in r) throw new Error(r.error);
  assertEquals(r.messages[0].apns_env, null);
  assertEquals(r.messages[0].title, "Xpenzes");
  assertEquals(r.messages[0].thread_id, "xpenzes");
  assertEquals(r.messages[0].data, { n: "5", x: "" });
});

Deno.test("parseBody rejects bad input", () => {
  assertEquals("error" in parseBody(null), true);
  assertEquals("error" in parseBody({ messages: "x" }), true);
  assertEquals("error" in parseBody({ messages: [{ token: "a", platform: "web", body: "b" }] }), true);
  assertEquals("error" in parseBody({ messages: [{ token: "a", platform: "ios", body: "b" }] }), true);
  assertEquals("error" in parseBody({ messages: [{ token: "", platform: "android", body: "b" }] }), true);
  assertEquals("error" in parseBody({ messages: [{ token: "a", platform: "android", body: "" }] }), true);
  const many = Array.from({ length: MAX_MESSAGES + 1 }, () => ({ token: "a", platform: "android", body: "b" }));
  assertEquals("error" in parseBody({ messages: many }), true);
});

Deno.test("data cannot overwrite the aps dictionary", () => {
  const r = parseBody({ messages: [{ ...ios, data: { aps: "evil", type: "x" } }] });
  if ("error" in r) throw new Error(r.error);
  const body = JSON.parse(apnsRequest(r.messages[0]).body);
  assertEquals(body.aps.alert.title, "New Expense");
  assertEquals(body.type, "x");
});

Deno.test("secretMatches", () => {
  assertEquals(secretMatches("abc", "abc"), true);
  assertEquals(secretMatches("abd", "abc"), false);
  assertEquals(secretMatches("ab", "abc"), false);
  assertEquals(secretMatches(null, "abc"), false);
  assertEquals(secretMatches("abc", undefined), false);
  assertEquals(secretMatches("", ""), false);
});

Deno.test("base64url and pemToDer", () => {
  assertEquals(base64url(new Uint8Array([251, 255, 191])), "-_-_");
  assertEquals(base64url("hi"), "aGk");
  const pem = "-----BEGIN PRIVATE KEY-----\\nAQID\\n-----END PRIVATE KEY-----";
  assertEquals(Array.from(pemToDer(pem)), [1, 2, 3]);
});

Deno.test("apnsProviderToken: identical across isolates in a window, valid ES256, new in the next (P11)", async () => {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der))}\n-----END PRIVATE KEY-----`;
  const start = APNS_TOKEN_WINDOW_S * 1000;
  const first = await apnsProviderToken(pem, "KID", "TEAM", start);
  assertEquals(await apnsProviderToken(pem, "KID", "TEAM", start + APNS_TOKEN_WINDOW_S - 1), first);
  assertEquals((await apnsProviderToken(pem, "KID", "TEAM", start + APNS_TOKEN_WINDOW_S)) === first, false);

  const [h, p, s] = first.split(".");
  const bytes = (x: string) => Uint8Array.from(atob(x.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
  assertEquals(JSON.parse(new TextDecoder().decode(bytes(h))), { alg: "ES256", kid: "KID" });
  assertEquals(JSON.parse(new TextDecoder().decode(bytes(p))), { iss: "TEAM", iat: start });
  const ok = await crypto.subtle.verify(
    { name: "ECDSA", hash: "SHA-256" },
    pair.publicKey,
    bytes(s),
    new TextEncoder().encode(`${h}.${p}`),
  );
  assertEquals(ok, true);
});

Deno.test("apnsRequest picks host by environment and sets headers", () => {
  const s = apnsRequest(ios);
  assertEquals(s.url, `https://api.sandbox.push.apple.com/3/device/${ios.token}`);
  assertEquals(s.headers["apns-topic"], "com.hoshizora.xpenzes.app");
  assertEquals(s.headers["apns-push-type"], "alert");
  assertEquals(s.headers["apns-priority"], "10");
  const p = apnsRequest({ ...ios, apns_env: "production" });
  assertEquals(p.url.startsWith("https://api.push.apple.com/3/device/"), true);
  const body = JSON.parse(s.body);
  assertEquals(body.aps, { alert: { title: "New Expense", body: 'Bob added "Tea"' }, sound: "default", "thread-id": "g" });
  assertEquals(body.notification_id, "7");
});

Deno.test("fcmRequest shape", () => {
  const m: PushMessage = { ...ios, platform: "android", apns_env: null, token: "fcm:tok" };
  const r = fcmRequest("xpenzes-b1325", m);
  assertEquals(r.url, "https://fcm.googleapis.com/v1/projects/xpenzes-b1325/messages:send");
  const b = JSON.parse(r.body).message;
  assertEquals(b.token, "fcm:tok");
  assertEquals(b.notification, { title: "New Expense", body: 'Bob added "Tea"' });
  assertEquals(b.data.type, "expense");
  assertEquals(b.android.priority, "high");
  assertEquals(b.android.notification.channel_id, "default");
  assertEquals(b.android.notification.tag, "g");
});

Deno.test("classifyApns (P12)", () => {
  assertEquals(classifyApns(200, ""), "ok");
  assertEquals(classifyApns(410, '{"reason":"Unregistered"}'), "dead");
  assertEquals(classifyApns(400, '{"reason":"BadDeviceToken"}'), "dead");
  assertEquals(classifyApns(400, '{"reason":"DeviceTokenNotForTopic"}'), "dead");
  assertEquals(classifyApns(400, '{"reason":"PayloadTooLarge"}'), "error");
  assertEquals(classifyApns(403, '{"reason":"InvalidProviderToken"}'), "error");
  assertEquals(classifyApns(500, "not json"), "error");
});

Deno.test("classifyFcm (P12)", () => {
  assertEquals(classifyFcm(200, "{}"), "ok");
  assertEquals(classifyFcm(404, '{"error":{"status":"NOT_FOUND"}}'), "dead");
  assertEquals(
    classifyFcm(400, '{"error":{"status":"INVALID_ARGUMENT","details":[{"errorCode":"UNREGISTERED"}]}}'),
    "dead",
  );
  assertEquals(
    classifyFcm(400, '{"error":{"status":"INVALID_ARGUMENT","message":"The registration token is not a valid FCM registration token"}}'),
    "dead",
  );
  assertEquals(classifyFcm(400, '{"error":{"status":"INVALID_ARGUMENT","message":"Invalid JSON payload"}}'), "error");
  assertEquals(classifyFcm(401, '{"error":{"status":"UNAUTHENTICATED"}}'), "error");
  assertEquals(classifyFcm(503, "oops"), "error");
});
