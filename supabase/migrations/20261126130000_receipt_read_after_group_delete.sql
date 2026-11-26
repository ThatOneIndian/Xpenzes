-- Follow-up to 20261126120000_expense_checks_and_group_receipts.sql.
--
-- Deleting a group still left its receipt photos in Storage. 20261126120000 widened the receipts
-- DELETE policy with _may_delete_receipt(name), but Storage deletes with a WHERE on the object
-- name, so Postgres also requires the row to be visible under a SELECT policy. "Group members
-- read receipts" still required membership, which delete_group has just removed: the delete
-- matched nothing and Storage answered 200 anyway (found by the signed-in app test, 2026-11-26).
--
-- The SELECT policy now also allows a path recorded for the caller in receipt_deletions (for a
-- day, as for DELETE). Nothing else becomes readable: the group's rows are already gone.
--
-- Test: tests/receipt_read_after_group_delete_test.sql

drop policy if exists "Group members read receipts" on storage.objects;
create policy "Group members read receipts" on storage.objects for select to authenticated
  using (
    bucket_id = 'receipts'
    and (
      exists (select 1 from public.group_members gm
              where gm.group_id::text = (storage.foldername(objects.name))[1]
                and gm.user_id = auth.uid() and gm.status = 'accepted')
      or public._may_delete_receipt(objects.name)
    )
  );
