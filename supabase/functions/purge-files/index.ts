// purge-files: removes the photos of groups that are gone for good (specs/deleted-groups.md rule 5).
// Called only by the database (request_file_purge, daily) with the shared secret header
// x-push-secret, the same one as send-push. Takes no input: what to remove comes from
// public.file_purge_queue, which only the database writes.
// Secrets: PUSH_WEBHOOK_SECRET. SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY are provided by the platform.
import { secretMatches } from "../send-push/lib.ts";
import { type Backend, inList, purge, type QueuedFile } from "./lib.ts";

const env = (k: string) => Deno.env.get(k) ?? "";

async function call(method: string, path: string, body?: unknown): Promise<Response> {
  const res = await fetch(`${env("SUPABASE_URL")}${path}`, {
    method,
    headers: {
      apikey: env("SUPABASE_SERVICE_ROLE_KEY"),
      authorization: `Bearer ${env("SUPABASE_SERVICE_ROLE_KEY")}`,
      ...(body === undefined ? {} : { "content-type": "application/json" }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`${method} ${path.split("?")[0]}: ${res.status} ${(await res.text()).slice(0, 200)}`);
  return res;
}

const backend: Backend = {
  async next(limit) {
    const res = await call("GET", `/rest/v1/file_purge_queue?select=bucket_id,path&order=created_at,path&limit=${limit}`);
    return await res.json() as QueuedFile[];
  },
  async removeFiles(bucket, paths) {
    await (await call("DELETE", `/storage/v1/object/${bucket}`, { prefixes: paths })).body?.cancel();
  },
  async removeRows(bucket, paths) {
    const query = `bucket_id=eq.${bucket}&path=${encodeURIComponent(inList(paths))}`;
    await (await call("DELETE", `/rest/v1/file_purge_queue?${query}`)).body?.cancel();
  },
};

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
  if (!secretMatches(req.headers.get("x-push-secret"), env("PUSH_WEBHOOK_SECRET"))) {
    return new Response("unauthorized", { status: 401 });
  }
  try {
    return Response.json({ removed: await purge(backend) });
  } catch (e) {
    console.error(`purge failed: ${(e as Error).message}`); // the queue keeps the rest for tomorrow
    return new Response("failed", { status: 500 });
  }
});
