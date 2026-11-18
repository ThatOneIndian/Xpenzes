# Supabase backend

Project: **Xpenzses** (`xsdkwyudysilhzvlhfvd`, us-west-1, Postgres 17).

- `schema.sql` — snapshot of the live public schema (tables, RLS, storage policies, cron, RPCs),
  captured 2026-11-17. Reference for both native apps. Not a runnable migration.
- `migrations/` — new changes go here from now on (`supabase migration new <name>`).
- `functions/` — edge functions (none deployed yet).

## First-time setup

The live database has no recorded migrations (changes were pasted into the SQL editor).
To get a real baseline:

```bash
supabase link --project-ref xsdkwyudysilhzvlhfvd
supabase db pull          # writes a baseline migration from the live schema
```

## RPCs the apps call

| RPC | Used for |
| --- | --- |
| `create_expense_with_splits(p_expense, p_splits, p_frequency)` | Add expense (+ recurring), also settlements |
| `update_expense_with_splits(p_expense_id, p_expense, p_splits)` | Edit expense |
| `delete_expense(p_expense_id)` → receipt path | Delete expense |
| `delete_group(p_group_id)` → receipt paths | Delete group |
| `join_group_by_invite(p_code)` → group id | Invite link / QR |
| `reset_group_invite(p_group_id)` → new code | Owner resets link |
| `get_or_create_direct_group(p_friend)` → group id | 1:1 expense with a friend |
| `register_push_token(p_token)` | Save device push token |
| `get_pair_debts(p_group_ids)` → debts (text money) | Balances: who owes whom, per group and pair |
| `reminder_available_at(p_group_id, p_debtor)` → timestamptz or null | When the next reminder is allowed |
| `delete_my_account(p_confirmation)` → `deleted` / `wrong_confirmation` / `too_many_attempts` | Account deletion |

## Known issues to fix (found while capturing the schema)

1. **RLS is wide open on core tables.** Any signed-in user can read every expense, split,
   group, membership and friendship, insert expenses/splits/members into any group, update or
   delete anyone's `group_members` and `friends` rows, and insert a notification addressed to
   anyone.
   **Fixed 2026-11-17** (applied to production, verified): `migrations/20261117090000_tighten_rls.sql` limits each
   table to the people involved (see the header of that file), keeps every direct table call the
   shipped Expo app makes working, and adds the indexes the policies use.
2. **`create_expense_with_splits` doesn't check membership.** Same migration: it is now
   `SECURITY DEFINER` and rejects a caller, payer or split member who isn't an accepted member
   of the group, like `update_expense_with_splits`.

   **Before applying** run `tests/rls_tighten_test.sql`. It applies the migration, runs ~70
   allow/deny checks as five test users, and rolls everything back:
   ```bash
   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261117090000_tighten_rls.sql' \
     supabase/tests/rls_tighten_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
   ```
   It prints `ALL RLS TESTS PASSED`, or stops at the first `RLS TEST FAILED: <what>`.
   Then apply the migration, run `get_advisors` (security + performance), and smoke-test the
   Expo app with two accounts (create group, invite, accept, add expense, settle, remind).
3. **Push is Expo-only.** `send_push_for_notification` posts to `exp.host`. Native apps get raw
   APNs/FCM tokens, so add a `platform` column to `push_tokens` and an edge function that sends
   through APNs and FCM. Keep the Expo path until old installs are gone.
4. **Balances are computed on the device.** Fixed: `get_pair_debts` (migration
   `20261117140000`), tested against the fixture with `tests/get_pair_debts_test.sql`.

## Recent migrations

| Migration | What | Test | Production |
| --- | --- | --- | --- |
| `20261117090000_tighten_rls.sql` | Row-level security on core tables | `tests/rls_tighten_test.sql` | applied 2026-11-17 |
| `20261117140000_get_pair_debts.sql` | Balances RPC used by Home, Groups, group detail | `tests/get_pair_debts_test.sql` | applied (verified 2026-11-18) |
| `20261117160000_reminder_limit.sql` | One reminder per sender/recipient/group per 24h; `notifications.group_id` | `tests/reminder_limit_test.sql` | applied (verified 2026-11-18) |
