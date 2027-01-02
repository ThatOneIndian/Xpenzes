# Supabase backend

Project: **Xpenzses** (`xsdkwyudysilhzvlhfvd`, us-west-1, Postgres 17).

- `schema.sql` — snapshot of the live public schema (tables, RLS, storage policies, cron, RPCs),
  captured 2026-11-17. Reference for both native apps. Not a runnable migration.
- `migrations/` — new changes go here from now on (`supabase migration new <name>`).
- `functions/` — edge functions. `send-push/` (native APNs + FCM sender, specs/notifications.md P10-P12;
  deploy with `supabase functions deploy send-push --no-verify-jwt`; unit tests in `lib_test.ts`). Deployed 2026-12-10 (verify_jwt off; shared secret
  `PUSH_WEBHOOK_SECRET` = vault `push_webhook_secret`). `purge-files/` (removes the photos of groups that
  are gone for good, called daily by the database with the same secret, specs/deleted-groups.md; deploy
  with `supabase functions deploy purge-files --no-verify-jwt`; unit tests in `lib_test.ts`). `delete-account/`
  (the iPhone app calls it to delete an account that has Apple connected, specs/account.md rule 10; deploy with
  `supabase functions deploy delete-account --no-verify-jwt`; secrets `APPLE_SIGNIN_KEY_ID` and
  `APPLE_SIGNIN_PRIVATE_KEY` from a Sign in with Apple key, plus `APNS_TEAM_ID`; unit tests in `lib_test.ts`).
- `MODERATION.md` — how to handle reports, suspend someone and change the word filter.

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
| `delete_group(p_group_id)` → empty list | Delete group; kept 31 days (specs/deleted-groups.md) |
| `get_deleted_groups()` | Groups the caller can still restore, with the days left |
| `restore_group(p_group_id)` → `restored` / `not_found` | Any member brings a deleted group back |
| `join_group_by_invite(p_code)` → group id | Invite link / QR |
| `reset_group_invite(p_group_id)` → new code | Owner resets link |
| `get_or_create_direct_group(p_friend)` → group id | 1:1 expense with a friend |
| `register_push_token(p_token)` | Save device push token |
| `set_my_locale(p_locale)` | Save the effective app language (`en` / `ja` / `zh-Hans` / `zh-Hant`) so notifications and push read in it; other values raise 'Unsupported language' (22023) |
| `get_pair_debts(p_group_ids)` → debts (text money) | Balances: who owes whom, per group and pair |
| `get_extra_units(p_group_id, p_exclude_expense_id)` → extra (text, minor units) | Per member and currency, how far they are above or below their exact share, so uneven splits take turns (specs/add-expense.md rule 18) |
| `finalize_expense(p_expense_id, p_expense, p_splits)` → expense | Finalize a pending expense (final amount, rate, rescaled shares; one-way) |
| `reminder_available_at(p_group_id, p_debtor)` → timestamptz or null | When the next reminder is allowed |
| `get_group_messages(p_group_id, p_before_id, p_limit)` | Chat page, newest first (keyset on created_at, id; limit 1-100) |
| `delete_group_message(p_message_id)` | Soft-delete own chat message (idempotent); its photo's path lands in `chat_photo_deletions` |
| `get_group_chat_unread()` | Unread count (capped 100), muted flag and last message time for every group of the caller |
| `mark_group_chat_read(p_group_id)` | Mark the chat read, drop the caller's queued push |
| `set_group_chat_muted(p_group_id, p_muted)` | Mute / unmute pushes of one chat |
| `set_group_chat_open(p_group_id, p_open)` | Chat open for 60 s (suppresses pushes) / closed |
| `block_user(p_user)`, `unblock_user(p_user)`, `get_blocked_users()` | Block people (specs/chat-safety.md) |
| `report_content(p_kind, p_target, p_reason, p_details)` | Report a message, comment, expense or person |
| `accept_terms(p_version)` | Record that the caller accepted the terms of use |
| `delete_my_account(p_confirmation)` → `deleted` / `wrong_confirmation` / `too_many_attempts` | Account deletion |

The create / update / finalize / delete RPCs and `process_recurring_expenses` also write one row each
to `group_activity` (the group's activity log, specs/activity-log.md); clients only read it (select, RLS:
members).

## Deleting an account on request

For someone who asks by email instead of using the app. First make sure the request comes from the
account's own email address. Then, in the dashboard's SQL editor (it can't be undone):

```sql
select public._delete_account(id) from auth.users where email = 'person@example.com';
```

`deleted` means done, photos included. No row means no account has that address. App users can't call it.

## Running the SQL tests locally (no Docker)

`tests/local/run.sh` starts a throwaway Postgres 17 cluster (unix socket only, temp dir, stopped and
removed at exit; needs `initdb`/`pg_ctl`/`psql`, e.g. `brew install postgresql@17`), loads
`tests/local/bootstrap.sql` (a minimal stand-in for Supabase: `anon`/`authenticated`/`service_role`,
`auth.users` + `auth.uid()`, `storage.objects`, a `net.http_post` that only records requests in
`net.http_request_queue`, the `supabase_realtime` publication, Supabase's default grants), then
`schema.sql` (statements retried until their dependencies exist, commented triggers created) and the
grant/revoke statements of `migrations/`. Each argument is a test; `test:migration` inserts that
migration at the test's `-- >>> MIGRATION <<<` line (use it for a migration the snapshot doesn't
include yet, or to check that one re-applies cleanly):

```bash
supabase/tests/local/run.sh \
  supabase/tests/notification_language_test.sql:supabase/migrations/20261209120000_notification-language.sql \
  supabase/tests/payment_methods_test.sql:supabase/migrations/20261210120000_payment_methods.sql \
  supabase/tests/expense_comments_test.sql
```

It is not Supabase (no PostgREST, GoTrue, Storage API or pg_net worker), so a pass here doesn't
replace the rolled-back run against production before applying. Five older tests fail on the current
snapshot because they assert behavior later migrations changed (`delete_group_own_receipts_only`,
`receipt_read_after_group_delete`, `remove_jpy_rate_guard`, `rls_tighten`, `security_hardening`); the other 13 pass.

## Local test backend

`local/backend.sh start` runs a full Supabase (Auth, PostgREST, Realtime, Storage) on this machine with
made-up accounts, no Docker needed: see [local/README.md](local/README.md).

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
| `20261118120000_remove_jpy_and_rate_guard.sql` | Delete the 8 JPY expenses (backup in schema `backup`); CHECK that saved rates are plausible per currency | `tests/remove_jpy_rate_guard_test.sql` | applied 2026-11-18 (verified: 0 JPY left, 8 expenses + 18 splits backed up) |
| `20261118150000_pair_debts_open_usd.sql` | `get_pair_debts.amount_usd` counts only open currencies (no settled-currency drift); apps convert debts from it | `tests/get_pair_debts_test.sql` | applied (verified 2026-11-26: live `get_pair_debts` sums USD over open currencies only) |
| `20261123120000_security_hardening.sql` | Security review fixes: settlement notices capped at one per sender→recipient per 8h; policy helpers (`_friend_status`, `_is_group_member`, `_is_direct_group`) answer only for the caller; removed members can't edit/delete their old expenses; removing a member resets the invite code; receipts bucket limited to JPEG ≤ 5 MB at `<group-id>/<uuid>.jpg` | `tests/security_hardening_test.sql` (passed against production in a rolled-back transaction, 2026-11-23) | applied 2026-11-23 (verified: triggers, guarded helpers, bucket limits, upload rule) |
| `20261123130000_notification_group_and_anon.sql` | Settlement/reminder notifications must carry a `group_id` both people are in; signed-out callers can't run `join_group_by_invite`, `get_or_create_direct_group`, `register_push_token` | `tests/notification_group_and_anon_test.sql` (passed against production in a rolled-back transaction, 2026-11-23) | applied (verified 2026-11-26: insert policy requires `group_id`; anon has no EXECUTE on the three RPCs) |
| `20261126120000_expense_checks_and_group_receipts.sql` | Expense RPCs reject null/non-positive amounts, negative splits, split rows without a person and the same person twice (plus matching CHECKs and a unique `(expenses_id, user_id)` index); `delete_group` records its receipt paths in `receipt_deletions` so the owner can still remove the photos after the memberships are gone | `tests/expense_checks_and_group_receipts_test.sql` (passed against production in a rolled-back transaction, 2026-11-26) | applied 2026-11-26 (verified: both RPCs call the checks, CHECKs validated, unique index, `delete_group` records receipts, storage policy uses `_may_delete_receipt`, helper/table not exposed) |
| `20261126130000_receipt_read_after_group_delete.sql` | The receipts SELECT policy also allows paths recorded for the caller by `delete_group`: Storage's delete needs the row visible, so 20261126120000 alone still left the photos | `tests/receipt_read_after_group_delete_test.sql` (passed against production in a rolled-back transaction, 2026-11-26; the same scenario without it shows the photo invisible to the owner) | applied 2026-11-26 (verified: receipts SELECT policy uses `_may_delete_receipt`) |
| `20261126140000_delete_group_own_receipts_only.sql` | **Security:** `delete_group` records/returns only photos in the deleted group's own folder; before, an expense pointing at another group's photo let the group's owner delete that photo after deleting their group. Clears earlier `receipt_deletions` rows | `tests/delete_group_own_receipts_only_test.sql` (passed against production in a rolled-back transaction, 2026-11-26; the same attack against the live function succeeded) | applied 2026-11-26 (verified: `delete_group` filters by its own folder; `receipt_deletions` cleared) |
| `20261127120000_expense_created_by.sql` | `expenses.created_by` (set to the caller; existing rows = payer; recurring runs = the rule's creator); `_can_manage_expense` allows creator, payer or group owner | `tests/expense_created_by_test.sql` (passed against production in a rolled-back transaction, 2026-11-27) | applied 2026-11-27 (verified: column + index, every expense has a creator, `_can_manage_expense` and the recurring job use it) |
| `20261127130000_pair_breakdown.sql` | `get_pair_breakdown(group, debtor, creditor)`: the expenses behind a pair debt, signed from the debtor's side, flagged `since_even` (rows after the pair was last even per currency, which add up to the debt) | `tests/pair_breakdown_test.sql` (passed against production in a rolled-back transaction, 2026-11-27) | applied 2026-11-27 (verified: function exists, not callable signed out) |
| `20261128120000_expense_hardening.sql` | Receipt paths must be `<group_id>/<uuid>.jpg` (CHECK + both expense RPCs); index `receipt_deletions(user_id)`; expense notifications use the currency's decimals ("750 JPY") and carry `group_id`; edit/delete errors name the creator too; `delete_my_account` ignores already-deleted members when deleting empty groups and handing off ownership, and matches recurring splits case-insensitively; `get_pair_breakdown` empty for debtor = creditor. Replaces the never-applied `20261126130000_receipt_path_guard_and_account_deletion.sql` (removed) | `tests/expense_hardening_test.sql` (passed against production in a rolled-back transaction, 2026-11-28) | applied 2026-11-28 (verified: CHECK validated, helper private, index, JPY format, both RPCs check paths, new messages, account-deletion and breakdown guards) |
| `20261128130000_performance.sql` | Advisor items, no behavior change: covering indexes for 7 foreign keys; 6 policies use `(select auth.uid())` (`userauth` insert now `to authenticated`, same effect); `account_deletion_attempts` gets a primary key and a `(user_id, attempted_at)` index | `tests/performance_test.sql` (passed against production in a rolled-back transaction, 2026-11-28) | applied and verified 2026-11-28 (8 indexes, 6 policies wrapped, primary key; performance advisor down to INFO-only: `backup.*` tables and new unused indexes) |
| `20261128140000_notification_dash_encoding.sql` | Re-creates `create_expense_with_splits` unchanged except the notification em dash is `chr(8212)`: 20261128120000 went through a non-UTF-8 clipboard and the live function wrote a garbled dash. File is pure ASCII. Repairs any garbled `notifications` rows | `tests/notification_dash_test.sql` (passed against production in a rolled-back transaction, 2026-11-28) | applied and verified 2026-11-28 (live function body identical to the file; no function or notification row holds the garbled sequence; a new expense notification reads "... — your share is 5.00 USD") |
| `20261130120000_currency_twd.sql` | New Taiwan dollar: `_currency_decimals` TWD = 0, rate band 0.015-0.06 USD, fallback 1/32, `store_fx_rates` also saves TWD. File is pure ASCII | `tests/currency_twd_test.sql` (passed against production in a rolled-back transaction, 2026-11-30) | applied and verified 2026-11-30 (all four live function bodies identical to the file; `_currency_decimals('TWD')` = 0, fallback 0.03125, a 0.31 TWD rate is rejected, `store_fx_rates` saves TWD) |
| `20261208120000_expense_comments.sql` | `expense_comments` table (members comment on expenses; written directly via PostgREST, guarded by RLS + a BEFORE trigger that trims/validates and fills `group_id`), notifications for payer and share holders, `notifications.kind`/`params`, realtime. File is pure ASCII | `tests/expense_comments_test.sql` (passed against production in a rolled-back transaction, 2026-12-08) | applied and verified 2026-12-08 (the three live trigger function bodies identical to the file by md5; 4 comment policies, notifications insert policy with `kind is distinct from 'comment'`, 3 triggers, grants select/insert/delete + update(body), realtime publication, 3 indexes; rolled-back smoke test: trimmed body, server group_id, one `comment` notification with params; security advisor shows nothing new) |
| `20261208130000_group_chat.sql` | Group chat: `group_messages` (RLS + BEFORE trigger: trim/validate, rate limit 20/min with SQLSTATE `GC429`, soft delete), `group_chat_reads`, server-only `group_chat_push_queue` (AFTER INSERT trigger, never blocks), 6 RPCs, realtime. File is pure ASCII | `tests/group_chat_test.sql` | applied 2026-12-08 |
| `20261209120000_notification-language.sql` | Notifications in the reader's language: `profiles.locale` (CHECK `profiles_locale_valid`) + `set_my_locale`; `create_expense_with_splits` writes kind `expense_added` + params (English message unchanged); client settlement/reminder rows may carry kind = type with only their inputs (`expense_id`; `amount` + `currency`) and the new BEFORE INSERT trigger `notifications_fill_client_params` rebuilds params + English message from server data or raises 'Invalid notification' (22023); insert policy allows only kind null + params null or kind = type (`expense_added`/`comment` server-only); server-only `notification_strings` (seed generated by `scripts/gen_notification_strings.py`, `--check` verifies it) + `render_notification`; `send_push_for_notification` pushes in the recipient's language and adds `kind` to the data; `delete_my_account` clears `locale`. File is pure ASCII | `tests/notification_language_test.sql` (passed on a local Postgres 17 via `tests/local/run.sh`, and against production in a rolled-back transaction, 2026-12-09) | applied 2026-12-09 |
| `20261210120000_payment_methods.sql` | Pay links (specs/pay-links.md): `payment_methods` (kind venmo/cashapp/paypal, normalized public handle checked by `_payment_handle_ok`, sort_order, one row per kind per user; no bank data), RLS own rows only + column grants (insert kind/handle/sort_order, update handle/sort_order), security-definer RPC `get_payment_methods(target)` (self or accepted co-member only, skips deleted accounts), trigger `profiles_clear_payment_methods` clears rows when delete_my_account anonymizes the profile. File is pure ASCII | `tests/payment_methods_test.sql` (passed against production in a rolled-back transaction, 2026-12-09) | applied 2026-12-09 |
| `20261210140000_native-push.sql` | Native push (specs/notifications.md P7-P12): `push_tokens.platform` (ios/android/expo, default expo) + `apns_env` (sandbox/production for ios) with token-shape checks; `register_push_token(token, platform, apns_env)` (old one-arg call still works) and `unregister_push_token(token)`; server-only `_push_send_native` (pg_net POST to edge function `send-push` with header `x-push-secret` from vault `push_webhook_secret`; sends nothing without it), `_push_send_expo`, `_push_to_user`; `send_push_for_notification` now fans out to Expo + native; `_render_chat_push` + `flush_group_chat_pushes()` (10 s collapse, 1 h stale drop, re-checks member/mute/open/deleted) on pg_cron `flush-group-chat-pushes` every minute. File is pure ASCII | `tests/native_push_test.sql` (passed against production in a rolled-back transaction, 2026-12-10) | applied 2026-12-10 |
| `20261215170000_reactions_mentions.sql` | Reactions and @mentions (specs/reactions-mentions.md): `expense_comments.mentions` / `group_messages.mentions` uuid[] normalized by `_normalize_mentions` (accepted members, not author, not deleted, no dupes, none in direct groups, >20 sent = 23514); `expense_comment_reactions` / `group_message_reactions` (PK item+user+emoji, six-emoji palette, RLS: members read, add/remove own; realtime); mention notifications `comment_mention` / `chat_mention` (chat mentions reach muted members, skip open chats; mentioned users skipped by the plain comment notification and the batched chat push; edits notify added / delete removed; deletes clean up); soft delete drops reactions; `get_group_messages` returns `mentions` + `reactions` (dropped and recreated); `render_notification` + seed for the new kinds. File is pure ASCII | `tests/reactions_mentions_test.sql` (local Postgres) | applied to production 2026-12-16 (owner approved) |
| `20261222114500_group_archives.sql` | Archive a group (specs/archive-group.md): `group_archives` (group_id, user_id), own rows only, accepted members of normal groups insert; cascades from `group_members`, its only foreign key on purpose (see the file). File is pure ASCII | `tests/group_archives_test.sql` (local Postgres) | applied to production 2026-12-22 (owner approved; RLS, policies, grants and the single foreign key verified) |
| `20261222140000_multiple_payers.sql` | Several people paying for one expense (specs/multiple-payers.md): `expenses.payers` jsonb (null = one payer) with CHECK `expenses_payers_valid`; create/update RPCs take `payers` in `p_expense` (an update without the key, i.e. Beta 6 and older, keeps them or is refused); `get_pair_debts` and `get_pair_breakdown` settle those expenses through `_multi_payer_debts`; `_can_manage_expense`, `_log_expense_activity` and `notify_expense_comment` know every payer. Apply after `20261222120000_expense_note.sql`. File is pure ASCII | `tests/multiple_payers_test.sql`, `tests/get_pair_debts_test.sql` (local Postgres) | applied to production 2026-12-22 (as 20261222151522) |
| `20261226120000_faster_expense_reads.sql` | Same access rule, checked once per query instead of once per row: the read policies on `expenses` / `expense_splits` use `_my_group_ids()` / `_my_expense_ids()` (security definer, caller only, not callable signed out). `get_pair_debts()` took 152 ms in production, nearly all of it in the old check. File is pure ASCII | `tests/faster_expense_reads_test.sql` (local Postgres) | applied to production 2026-12-26 (as 20261226055903, owner approved; all 37 accounts see the same rows as under the old rule, signed out sees none) |
| `20261228100000_deleted_groups.sql` | Recently deleted groups (specs/deleted-groups.md): `delete_group` keeps the group for 31 days by moving its `group_members` rows to `deleted_group_members` and stamping `groups.deleted_at`; `get_deleted_groups`, `restore_group`; daily cron `purge-deleted-groups` with `file_purge_queue` and the edge function `purge-files`; no direct delete of `groups` rows. Deploy `purge-files` first. File is pure ASCII | `tests/deleted_groups_test.sql` (local Postgres) | applied 2026-12-28 (prod version 20261228183112), `purge-files` deployed first |
| `20261228120000_delete_account_content.sql` | Deleting an account also deletes what the person wrote and uploaded (specs/account.md rule 6): `_erase_account_content` (chat messages soft-deleted, comments, reactions, notes, receipts, notifications they sent; files into `file_purge_queue`), called by the new server-only `_delete_account(user)`, which `delete_my_account` runs after checking the confirmation. Apply after `20261228100000_deleted_groups.sql`; deploy `purge-files` with it. Also refuses friend requests to a deleted account (trigger `refuse_deleted_friend`). File is pure ASCII | `tests/delete_account_content_test.sql` (local Postgres 16 and 17) | applied 2027-01-01 (prod version 20270101175523), `delete-account` deployed 2026-12-28 |
| `20261228130000_chat_safety.sql` | Chat safety (specs/chat-safety.md): `user_blocks` + RPCs, the message and comment read policies and the chat RPCs leave out people the caller blocked, blocked pairs can't send friend requests, write 1:1 chat messages or add 1:1 expenses (`BL403`), their notifications and pushes are dropped; `blocked_terms` + triggers refuse offensive text (`OC422`); `content_reports`, `moderators`, `report_content`, server-only `resolve_report`, daily cron `purge-content-reports`; `terms_acceptances` + `accept_terms`; account deletion clears all of it through a `profiles` trigger. Older app versions keep working. File is pure ASCII | `tests/chat_safety_test.sql` (local Postgres) | applied and verified 2027-01-01 (prod version 20270101175718; function bodies identical to the file; RLS, triggers, grants and the daily cron job checked) |
| `20270101120000_delete_confirmation.sql` | `delete_my_account` asks for what the app asks for (specs/account.md rule 4): the password only when the account has an email sign-in method, else the email address. Before, a Google or Apple account with a stored password (two in production) was always refused. Apply after `20261228120000_delete_account_content.sql`. File is pure ASCII | `tests/delete_account_content_test.sql` (local Postgres) | applied and verified 2027-01-02 (prod version 20270102112406; function bodies identical to the file) |
| `20270102120000_expense_checks_and_repeats.sql` | A monthly repeat keeps its day (31 Jan, 28 Feb, 31 Mar; `anchor_day`), repeats stop when the payer or someone they charge is removed from the group (specs/recurring-and-export.md rules 2 and 2a), and triggers on `expenses` / `expense_splits` refuse unknown currencies, amounts with too many decimals and turning a payment into an expense. Works with every released app version. File is pure ASCII | `tests/expense_checks_and_repeats_test.sql` (local Postgres) | applied and verified 2027-01-02 (prod version 20270102113926; function bodies identical to the file; triggers and grants checked) |

### Currency data fix (2026-11-18)

`expenses.exchange_rate_to_usd` defaults to 1.0, and the Expo app only began sending a real rate
on 2026-05-29. Every non-USD expense saved before then had rate 1.0, so ¥ counted as $ wherever
currencies were combined in USD (`get_pair_debts` mixed-currency debts and Home totals). Example:
a ¥25 debt displayed as $25 and was settled with $25 (the you ↔ cruh pair).

Affected rows: JPY 32, 37, 40, 49, 51 and EUR 39, 45 (all rate 1.0). JPY 54, 55, 61 had real
rates. The owner chose to delete all eight JPY expenses rather than correct their rates. The
two EUR rows net to zero between their pair, so they don't change any balance and stay.

Known effects after deletion (accepted by the owner): the test-reviewer ↔ tester2 pair shows a
$1.26 debt (its yen expense is gone, its USD settlement stays), and real yen debts in group
33742d51 (e.g. ¥1067 owed to misterpika) are gone. The cruh overpayment remains as
"you owe cruh $25.00".

Restore if needed: `insert into public.expenses select * from backup.jpy_expenses_20261118;`
then the same for `expense_splits` (drop the rate CHECK first: those rows have rate 1.0).
