// delete-account: delete_my_account plus revoking Sign in with Apple (specs/account.md rule 10).
// Called by the iPhone app when the account has Apple connected; everyone else calls the RPC directly.
// POST {confirmation, apple_code} with the user's access token -> {result, apple_revoked}. The RPC
// checks the token and the confirmation, so deploy with --no-verify-jwt.
// Apple is only contacted after the account is deleted: a wrong password must not disconnect it.
// Secrets: APPLE_SIGNIN_KEY_ID, APPLE_SIGNIN_PRIVATE_KEY (a key with Sign in with Apple enabled) and
// APNS_TEAM_ID (shared with send-push). Without them accounts are still deleted, apple_revoked = false.
import { parseInput, revokeApple } from "./lib.ts";

const env = (k: string) => Deno.env.get(k) ?? "";

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
  const authorization = req.headers.get("authorization");
  const apikey = req.headers.get("apikey");
  if (!authorization || !apikey) return new Response("unauthorized", { status: 401 });
  const input = parseInput(await req.json().catch(() => null));
  if (!input) return new Response("bad request", { status: 400 });

  const rpc = await fetch(`${env("SUPABASE_URL")}/rest/v1/rpc/delete_my_account`, {
    method: "POST",
    headers: { apikey, authorization, "content-type": "application/json" },
    body: JSON.stringify({ p_confirmation: input.confirmation }),
  });
  if (!rpc.ok) {
    return new Response(await rpc.text(), { status: rpc.status, headers: { "content-type": "application/json" } });
  }
  const result = await rpc.json();

  let revoked = false;
  const key = {
    teamId: env("APNS_TEAM_ID"),
    keyId: env("APPLE_SIGNIN_KEY_ID"),
    privateKey: env("APPLE_SIGNIN_PRIVATE_KEY"),
  };
  if (result === "deleted" && input.appleCode) {
    if (key.teamId && key.keyId && key.privateKey) {
      try {
        revoked = await revokeApple(input.appleCode, key, fetch);
      } catch (e) {
        console.error(`apple revoke failed: ${(e as Error).message}`);
      }
    } else console.error("apple revoke skipped: the Sign in with Apple key is not set");
  }
  return Response.json({ result, apple_revoked: revoked });
});
