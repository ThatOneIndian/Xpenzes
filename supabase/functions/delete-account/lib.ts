// Deletes the caller's account and disconnects Sign in with Apple (specs/account.md rule 10).
// Kept apart from index.ts so it can be tested without a server.
import { base64url, jwtSigningInput, pemToDer } from "../send-push/lib.ts";

/** The app's bundle ID: codes from the native Apple sheet belong to it, not to a Services ID. */
export const APPLE_CLIENT_ID = "com.hoshizora.xpenzes.app";
const APPLE = "https://appleid.apple.com";
const ATTEMPTS = 3;

export interface Input {
  confirmation: string;
  appleCode: string | null;
}

export function parseInput(raw: unknown): Input | null {
  if (typeof raw !== "object" || raw === null) return null;
  const { confirmation, apple_code } = raw as Record<string, unknown>;
  if (typeof confirmation !== "string" || confirmation.length > 1000) return null;
  if (apple_code === undefined || apple_code === null) return { confirmation, appleCode: null };
  if (typeof apple_code !== "string" || !/^[A-Za-z0-9._-]{1,2000}$/.test(apple_code)) return null;
  return { confirmation, appleCode: apple_code };
}

export interface AppleKey {
  teamId: string;
  keyId: string;
  privateKey: string;
}

/** Apple's client secret: an ES256 JWT, valid for five minutes. */
export async function appleClientSecret(k: AppleKey, nowS: number): Promise<string> {
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(k.privateKey),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const input = jwtSigningInput({ alg: "ES256", kid: k.keyId }, {
    iss: k.teamId,
    iat: nowS,
    exp: nowS + 300,
    aud: APPLE,
    sub: APPLE_CLIENT_ID,
  });
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(input));
  return `${input}.${base64url(new Uint8Array(sig))}`;
}

export type Fetch = (url: string, init: RequestInit) => Promise<Response>;

/** Trades the one-time code for a token and revokes it. False when Apple didn't confirm. */
export async function revokeApple(
  code: string,
  key: AppleKey,
  fetch_: Fetch,
  nowS = Math.floor(Date.now() / 1000),
  wait = (ms: number) => new Promise<void>((r) => setTimeout(r, ms)),
): Promise<boolean> {
  const client_secret = await appleClientSecret(key, nowS);

  // Tries again when Apple can't be reached or has a problem of its own; a 4xx won't change.
  async function post(path: string, fields: Record<string, string>): Promise<Response | null> {
    for (let i = 1; i <= ATTEMPTS; i++) {
      let problem: string;
      try {
        const res = await fetch_(`${APPLE}${path}`, {
          method: "POST",
          headers: { "content-type": "application/x-www-form-urlencoded" },
          body: new URLSearchParams({ client_id: APPLE_CLIENT_ID, client_secret, ...fields }).toString(),
          signal: AbortSignal.timeout(5000),
        });
        if (res.ok) return res;
        problem = `${res.status} ${(await res.text()).slice(0, 200)}`;
        if (res.status < 500 && res.status !== 429) i = ATTEMPTS;
      } catch (e) {
        problem = (e as Error).message;
      }
      console.warn(`apple ${path}: ${problem}`);
      if (i < ATTEMPTS) await wait(500 * i);
    }
    return null;
  }

  const exchanged = await post("/auth/token", { grant_type: "authorization_code", code });
  if (!exchanged) return false;
  const { refresh_token, access_token } = await exchanged.json();
  const token = refresh_token ?? access_token;
  if (!token) return false;
  const revoked = await post("/auth/revoke", {
    token,
    token_type_hint: refresh_token ? "refresh_token" : "access_token",
  });
  await revoked?.body?.cancel();
  return revoked !== null;
}
