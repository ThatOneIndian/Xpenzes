// deno test supabase/functions/purge-files/lib_test.ts
import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { type Backend, BATCH, inList, purge, type QueuedFile } from "./lib.ts";

class Fake implements Backend {
  files: string[] = [];
  failFiles = false;
  constructor(public queue: QueuedFile[]) {}
  next(limit: number) {
    return Promise.resolve(this.queue.slice(0, limit));
  }
  removeFiles(bucket: string, paths: string[]) {
    if (this.failFiles) return Promise.reject(new Error("storage down"));
    this.files.push(...paths.map((p) => `${bucket}/${p}`));
    return Promise.resolve();
  }
  removeRows(bucket: string, paths: string[]) {
    this.queue = this.queue.filter((f) => f.bucket_id !== bucket || !paths.includes(f.path));
    return Promise.resolve();
  }
}

Deno.test("removes every file from its own bucket, then the rows", async () => {
  const fake = new Fake([{ bucket_id: "receipts", path: "g/1.jpg" }, { bucket_id: "chat-photos", path: "g/a/2.jpg" }]);
  assertEquals(await purge(fake), 2);
  assertEquals(fake.files, ["receipts/g/1.jpg", "chat-photos/g/a/2.jpg"]);
  assertEquals(fake.queue, []);
});

Deno.test("works through several batches", async () => {
  const fake = new Fake(Array.from({ length: BATCH * 2 + 5 }, (_, i) => ({ bucket_id: "receipts", path: `g/${i}.jpg` })));
  assertEquals(await purge(fake), BATCH * 2 + 5);
  assertEquals(fake.queue.length, 0);
});

Deno.test("a failed removal keeps the rows for the next run", async () => {
  const fake = new Fake([{ bucket_id: "receipts", path: "g/1.jpg" }]);
  fake.failFiles = true;
  await assertRejects(() => purge(fake));
  assertEquals(fake.queue.length, 1);
});

Deno.test("never touches another bucket", async () => {
  const fake = new Fake([{ bucket_id: "avatars", path: "x.jpg" }]);
  await assertRejects(() => purge(fake));
  assertEquals(fake.files, []);
});

Deno.test("quotes list values", () => {
  assertEquals(inList(["a/b.jpg", 'x"y']), 'in.("a/b.jpg","x\\"y")');
});
