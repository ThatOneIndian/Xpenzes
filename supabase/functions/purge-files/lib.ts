// Works through public.file_purge_queue: removes the files from Storage, then their rows
// (specs/deleted-groups.md rule 5). Kept apart from index.ts so it can be tested without a server.

export type QueuedFile = { bucket_id: string; path: string };

export interface Backend {
  /** Up to `limit` queued files. */
  next(limit: number): Promise<QueuedFile[]>;
  /** Removes files of one bucket; files that are already gone are not an error. */
  removeFiles(bucket: string, paths: string[]): Promise<void>;
  removeRows(bucket: string, paths: string[]): Promise<void>;
}

export const BATCH = 100;
/** The rest waits for the next daily run. */
export const MAX_BATCHES = 50;
const BUCKETS = ["receipts", "chat-photos"];

/** Throws when a step fails; the rows of files not yet removed are still queued then. */
export async function purge(backend: Backend): Promise<number> {
  let removed = 0;
  for (let i = 0; i < MAX_BATCHES; i++) {
    const files = await backend.next(BATCH);
    if (files.length === 0) break;
    for (const bucket of new Set(files.map((f) => f.bucket_id))) {
      if (!BUCKETS.includes(bucket)) throw new Error(`unexpected bucket ${bucket}`);
      const paths = files.filter((f) => f.bucket_id === bucket).map((f) => f.path);
      await backend.removeFiles(bucket, paths);
      await backend.removeRows(bucket, paths);
      removed += paths.length;
    }
  }
  return removed;
}

/** PostgREST `in.(...)` with every value quoted. */
export function inList(values: string[]): string {
  return `in.(${values.map((v) => `"${v.replace(/(["\\])/g, "\\$1")}"`).join(",")})`;
}
