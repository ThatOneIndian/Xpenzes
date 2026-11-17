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
| `delete_my_account(p_confirmation)` → `deleted` / `wrong_confirmation` / `too_many_attempts` | Account deletion |

## Known issues to fix (found while capturing the schema)

1. **RLS is wide open on core tables.** Any signed-in user can read every expense, split,
   group, membership and friendship, insert expenses/splits/members into any group, update or
   delete anyone's `group_members` and `friends` rows, and insert a notification addressed to
   anyone. The policies are `using (true)`. The native apps will ship the same publishable key,
   so tighten these to "accepted member of the group" (and "own rows" for friends) before
   release. Do it as a migration and test with two accounts.
2. **`create_expense_with_splits` doesn't check membership.** Unlike the update RPC, it never
   verifies the payer and split users belong to the group.
3. **Push is Expo-only.** `send_push_for_notification` posts to `exp.host`. Native apps get raw
   APNs/FCM tokens, so add a `platform` column to `push_tokens` and an edge function that sends
   through APNs and FCM. Keep the Expo path until old installs are gone.
4. **Balances are computed on the device** by downloading every expense and split in the
   user's groups. Plan: move this to a Postgres RPC (see `specs/balances.md`).
