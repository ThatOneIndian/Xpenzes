// deno test supabase/functions/delete-account/lib_test.ts
import { assert, assertEquals } from "jsr:@std/assert@1";
import { APPLE_CLIENT_ID, appleClientSecret, type AppleKey, parseInput, revokeApple } from "./lib.ts";

const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
const key: AppleKey = {
  teamId: "TEAM",
  keyId: "KEY",
  privateKey: `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...der))}\n-----END PRIVATE KEY-----`,
};
const decode = (s: string) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
const json = (s: string) => JSON.parse(new TextDecoder().decode(decode(s)));

/** Answers in order and records what was asked. */
function apple(...answers: (Response | Error)[]) {
  const calls: { url: string; form: Record<string, string> }[] = [];
  return {
    calls,
    fetch: (url: string, init: RequestInit) => {
      calls.push({ url, form: Object.fromEntries(new URLSearchParams(init.body as string)) });
      const a = answers.shift()!;
      return a instanceof Error ? Promise.reject(a) : Promise.resolve(a);
    },
  };
}
const run = (a: ReturnType<typeof apple>) => revokeApple("code", key, a.fetch, 1000, () => Promise.resolve());

Deno.test("input: the code is optional, anything odd is refused", () => {
  assertEquals(parseInput({ confirmation: "pw" }), { confirmation: "pw", appleCode: null });
  assertEquals(parseInput({ confirmation: "pw", apple_code: "c1.0.ab-_" }), { confirmation: "pw", appleCode: "c1.0.ab-_" });
  for (const bad of [null, "x", {}, { confirmation: 1 }, { confirmation: "pw", apple_code: "a&b" }, { confirmation: "pw", apple_code: "" }]) {
    assertEquals(parseInput(bad), null);
  }
});

Deno.test("client secret: signed for Apple with the app's bundle ID", async () => {
  const [h, p, s] = (await appleClientSecret(key, 1000)).split(".");
  assertEquals(json(h), { alg: "ES256", kid: "KEY" });
  assertEquals(json(p), { iss: "TEAM", iat: 1000, exp: 1300, aud: "https://appleid.apple.com", sub: APPLE_CLIENT_ID });
  assert(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pair.publicKey, decode(s), new TextEncoder().encode(`${h}.${p}`)));
});

Deno.test("trades the code, then revokes the refresh token", async () => {
  const a = apple(Response.json({ access_token: "acc", refresh_token: "ref" }), new Response(null));
  assertEquals(await run(a), true);
  assertEquals(a.calls.map((c) => c.url), ["https://appleid.apple.com/auth/token", "https://appleid.apple.com/auth/revoke"]);
  assertEquals([a.calls[0].form.code, a.calls[0].form.grant_type, a.calls[0].form.client_id], ["code", "authorization_code", APPLE_CLIENT_ID]);
  assertEquals([a.calls[1].form.token, a.calls[1].form.token_type_hint], ["ref", "refresh_token"]);
});

Deno.test("a used or expired code isn't tried again", async () => {
  const a = apple(Response.json({ error: "invalid_grant" }, { status: 400 }));
  assertEquals(await run(a), false);
  assertEquals(a.calls.length, 1);
});

Deno.test("tries again when Apple is down, up to three times", async () => {
  const back = apple(Response.json({ refresh_token: "ref" }), new Response("", { status: 503 }), new Error("reset"), new Response(null));
  assertEquals(await run(back), true);
  const down = apple(new Error("a"), new Error("b"), new Error("c"));
  assertEquals(await run(down), false);
  assertEquals(down.calls.length, 3);
});
