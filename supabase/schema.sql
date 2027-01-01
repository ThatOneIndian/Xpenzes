-- Xpenzes database snapshot (public schema), captured 2026-11-17 from project xsdkwyudysilhzvlhfvd.
-- REFERENCE ONLY: this file documents the live schema for the native apps. It was assembled from
-- catalog queries, not from pg_dump. For a runnable baseline migration run `supabase db pull`.
-- Keep this file updated whenever a migration changes the schema.
--
-- Includes migrations/20261117090000_tighten_rls.sql (applied to production 2026-11-17) and later
-- migrations listed in supabase/README.md, incl. migrations/20261208120000_expense_comments.sql
-- (expense_comments table, notifications.kind/params) and migrations/20261208130000_group_chat.sql
-- (group_messages, group_chat_reads, group_chat_push_queue, chat RPCs) and
-- migrations/20261209120000_notification-language.sql (profiles.locale, set_my_locale,
-- notification kinds/params for every writer, notification_strings, render_notification) and
-- migrations/20261210120000_payment_methods.sql (payment_methods, get_payment_methods,
-- _payment_handle_ok; pay links, specs/pay-links.md) and
-- migrations/20261210140000_native-push.sql (push_tokens.platform/apns_env, register/unregister_push_token,
-- send-push edge function sender, flush_group_chat_pushes + cron; specs/notifications.md P7-P12) and
-- migrations/20261215140000_group_default_currency.sql (groups.default_currency; specs/group-currency.md).
-- migrations/20261215170000_reactions_mentions.sql (mentions columns, comment/message reactions,
-- comment_mention/chat_mention notifications; specs/reactions-mentions.md),
-- migrations/20261222114500_group_archives.sql (group_archives; specs/archive-group.md) and
-- migrations/20261222130000_chat_photos.sql (group_messages.photo_*, chat_photo_deletions, bucket
-- chat-photos; specs/chat-photos.md),
-- migrations/20261228100000_deleted_groups.sql (groups.deleted_at, deleted_group_members, get_deleted_groups,
-- restore_group, file_purge_queue + cron; specs/deleted-groups.md),
-- migrations/20261228120000_delete_account_content.sql (delete_my_account erases what the person wrote and
-- uploaded; _delete_account; specs/account.md rule 6) and
-- migrations/20261228130000_chat_safety.sql (user_blocks, content_reports, blocked_terms, terms_acceptances;
-- specs/chat-safety.md).
-- migrations/20270101120000_delete_confirmation.sql (delete_my_account asks for what the app asks for;
-- specs/account.md rule 4).
-- migrations/20270102120000_expense_checks_and_repeats.sql (anchor_day, group_members_stop_repeats,
-- expenses_check_money, expense_splits_check_money; specs/recurring-and-export.md rules 2 and 2a).

-- Extensions in use: pgcrypto, uuid-ossp, pg_net (extensions schema), pg_cron, supabase_vault.

-- ───────────────────────────── Tables ─────────────────────────────

create table public.profiles (
  id uuid primary key default gen_random_uuid() references auth.users(id),
  username text unique,
  full_name text,
  profile_pic_url text,
  home_currency text not null default 'USD',
  updated_at timestamptz default (now() at time zone 'utc'),
  locale text                                         -- app language for notifications/push, null = never saved = English (20261209120000)
    constraint profiles_locale_valid check (locale is null or locale in ('en', 'ja', 'zh-Hans', 'zh-Hant'))
);
create index idx_profiles_search on public.profiles (username, full_name);
create index idx_group_members_user on public.group_members (user_id, status);
create index idx_expenses_group on public.expenses (group_id);
create index idx_expenses_created_by on public.expenses (created_by);
create index idx_expense_splits_expense on public.expense_splits (expenses_id);
create unique index expense_splits_expense_user_key on public.expense_splits (expenses_id, user_id);
create index idx_friends_friend on public.friends (friend_id);
create index idx_recurring_expenses_group on public.recurring_expenses (group_id);
create index idx_notifications_user on public.notifications (user_id);
-- Foreign-key covering indexes (migrations/20261128130000_performance.sql)
create index idx_expense_splits_user on public.expense_splits (user_id);
create index idx_expenses_paid_by on public.expenses (paid_by);
create index idx_groups_created_by on public.groups (created_by);
create index idx_notifications_group on public.notifications (group_id);
create index idx_push_tokens_user on public.push_tokens (user_id);
create index idx_recurring_expenses_created_by on public.recurring_expenses (created_by);
create index idx_recurring_expenses_paid_by on public.recurring_expenses (paid_by);
create index idx_account_deletion_attempts_user_time on public.account_deletion_attempts (user_id, attempted_at);
create index idx_notifications_reminders on public.notifications (sender_id, user_id, created_at desc) where type = 'reminder';

create table public.groups (
  id uuid primary key default gen_random_uuid(),
  name text,
  description text,
  created_by uuid references public.profiles(id),
  is_direct boolean not null default false,          -- true = hidden 1:1 group for friend expenses
  invite_code text unique default substr(md5(gen_random_uuid()::text), 1, 10),
  created_at timestamptz not null default now(),
  default_currency text not null default 'USD'       -- new expenses start in it (20261215140000, specs/group-currency.md)
    constraint groups_default_currency_valid check (default_currency in ('USD', 'JPY', 'EUR', 'GBP', 'TWD')),
  deleted_at timestamptz,                             -- recently deleted (20261228100000, specs/deleted-groups.md)
  deleted_by uuid                                     -- no FK on purpose: a second one to profiles makes embeds ambiguous
);
create index idx_groups_deleted on public.groups (deleted_at) where deleted_at is not null;

create table public.group_members (
  id bigint generated by default as identity primary key,
  group_id uuid default gen_random_uuid() references public.groups(id) on delete cascade,
  user_id uuid default gen_random_uuid() references public.profiles(id),
  nickname text,
  status text default 'pending',                      -- 'pending' | 'accepted'
  constraint unique_group_user unique (group_id, user_id)
);

create table public.expenses (
  id bigint generated by default as identity primary key,
  group_id uuid default gen_random_uuid() references public.groups(id) on delete cascade,
  paid_by uuid default gen_random_uuid() references public.profiles(id),
  created_by uuid references public.profiles(id) default auth.uid(), -- who added it (20261127120000)
  description text,
  amount numeric constraint expenses_amount_positive check (amount > 0),
  currency text,                                      -- 'USD' | 'EUR' | 'GBP' | 'JPY' | 'TWD'
  exchange_rate_to_usd numeric(12,6) default 1.0,     -- 1 unit of currency = X USD, saved at creation.
                                                      -- CHECK expenses_rate_plausible (below): the 1.0
                                                      -- default is only valid for USD.
  category text not null default 'general',           -- 'settlement' marks Settle Up payments
  receipt_path text,                                  -- storage path in bucket 'receipts' (<group_id>/<uuid>.jpg)
  created_at timestamptz not null default now(),
  is_pending boolean not null default false,          -- pending expense: amount is a quote, left out of balances
                                                      -- until finalize_expense (20261214120000)
  quoted_amount numeric,                              -- the quote; set while pending, frozen at finalize
  finalized_at timestamptz,
  finalized_by uuid references public.profiles(id),
  note text                                           -- optional free text (20261222120000, specs/expense-notes.md)
    constraint expenses_note_length check (char_length(note) between 1 and 1000),
  payers jsonb,                                       -- several payers: [{user_id, amount_paid (text)}], paid_by = who paid
                                                      -- most; null = paid_by paid it all (20261222140000)
  constraint expenses_receipt_path_matches_group check (public._valid_receipt_path(group_id, receipt_path)),
  constraint expenses_pending_not_settlement check (not (is_pending and category = 'settlement')),
  constraint expenses_pending_has_quote check (not is_pending or quoted_amount is not null),
  constraint expenses_finalized_not_pending check (finalized_at is null or not is_pending),
  constraint expenses_payers_valid check (payers is null or (not is_pending and category <> 'settlement'
    and public._payers_ok(payers, amount, paid_by)))
);
create index idx_expenses_pending on public.expenses (group_id) where is_pending;  -- 20261214120000

create table public.expense_splits (
  id bigint generated by default as identity primary key,
  expenses_id bigint references public.expenses(id) on delete cascade,
  user_id uuid default gen_random_uuid() references public.profiles(id),
  amount_owed numeric constraint expense_splits_amount_owed_nonnegative check (amount_owed >= 0),
  percentage numeric
);

create table public.recurring_expenses (
  id bigint generated always as identity primary key,
  group_id uuid not null references public.groups(id) on delete cascade,
  created_by uuid not null default auth.uid() references public.profiles(id),
  paid_by uuid not null references public.profiles(id),
  description text not null,
  amount numeric not null,
  currency text not null default 'USD',
  exchange_rate_to_usd numeric not null default 1.0,
  category text not null default 'general',
  splits jsonb not null,                              -- [{user_id, amount_owed}]
  frequency text not null check (frequency in ('weekly', 'monthly')),
  next_run date not null,
  created_at timestamptz not null default now(),
  note text                                           -- copied to every expense it creates (20261222120000)
    constraint recurring_expenses_note_length check (char_length(note) between 1 and 1000),
  anchor_day smallint not null default extract(day from current_date)  -- the day a monthly one repeats on (20270102120000)
    constraint recurring_expenses_anchor_day_valid check (anchor_day between 1 and 31)
);

create table public.friends (
  id bigint generated by default as identity primary key,
  user_id uuid not null references public.profiles(id),
  friend_id uuid not null references public.profiles(id),
  status text default 'pending',                      -- 'pending' | 'accepted'; accepted = one row each way
  created_at timestamptz not null default timezone('utc', now()),
  unique (user_id, friend_id)
);

create table public.notifications (
  id bigint generated by default as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  type text not null,                                 -- e.g. 'expense', reminder, settlement
  message text not null,
  group_id uuid references public.groups(id) on delete cascade,  -- reminders/settlements (migration 20261117160000)
  is_read boolean default false,
  created_at timestamptz not null default timezone('utc', now()),
  kind text,                                          -- 'expense_added' | 'expense_pending_added' | 'expense_finalized' | 'settlement' | 'reminder' | 'comment' (null for old rows; 20261208120000, 20261209120000, 20261214120000)
  params jsonb                                        -- raw values the client puts into the localized text (null for old rows)
);

-- Comments on expenses (migration 20261208120000, specs/expense-comments.md). Written directly via
-- PostgREST: RLS + expense_comments_before_write (trims, validates, fills group_id/created_at/edited_at).
create table public.expense_comments (
  id bigint generated always as identity primary key,
  expense_id bigint not null references public.expenses(id) on delete cascade,
  group_id uuid not null references public.groups(id) on delete cascade,
  author_id uuid not null default auth.uid()
    constraint expense_comments_author_id_fkey references public.profiles(id),
  body text not null
    constraint expense_comments_body_length check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now(),
  edited_at timestamptz,
  mentions uuid[] not null default '{}'               -- normalized by expense_comments_mentions (20261215170000)
);
create index idx_expense_comments_expense on public.expense_comments (expense_id, created_at);
create index idx_expense_comments_group on public.expense_comments (group_id);
create index idx_expense_comments_author on public.expense_comments (author_id);

-- Group activity log (migration 20261215180000, specs/activity-log.md). Written only by
-- _log_expense_activity (called by the expense RPCs and process_recurring_expenses); members read.
create table public.group_activity (
  id bigint generated always as identity primary key,
  group_id uuid not null references public.groups(id) on delete cascade,
  expense_id bigint,                                   -- no FK: the expense may be gone
  actor_id uuid constraint group_activity_actor_id_fkey references public.profiles(id),
  action text not null constraint group_activity_action_check
    check (action in ('added', 'edited', 'deleted', 'finalized')),
  is_settlement boolean not null default false,
  is_pending boolean not null default false,
  is_recurring boolean not null default false,
  description text,
  amount numeric not null,
  currency text not null,
  old_amount numeric,
  old_currency text,
  old_description text,
  payer_id uuid constraint group_activity_payer_id_fkey references public.profiles(id),
  recipient_id uuid constraint group_activity_recipient_id_fkey references public.profiles(id),
  changes text[] not null default '{}',
  created_at timestamptz not null default now()
);
create index idx_group_activity_group_id on public.group_activity (group_id, id desc);
create index idx_group_activity_actor on public.group_activity (actor_id);
create index idx_group_activity_payer on public.group_activity (payer_id);
create index idx_group_activity_recipient on public.group_activity (recipient_id);

-- Group chat (migration 20261208130000, specs/group-chat.md). group_messages is written directly via
-- PostgREST (RLS + group_messages_before_write); reads/queue are written only by the RPCs / trigger.
create table public.group_messages (
  id bigint generated always as identity primary key,
  group_id uuid not null references public.groups(id) on delete cascade,
  author_id uuid not null default auth.uid()
    constraint group_messages_author_id_fkey references public.profiles(id),
  body text not null,
  created_at timestamptz not null default now(),
  edited_at timestamptz,
  deleted_at timestamptz,
  mentions uuid[] not null default '{}',              -- normalized by group_messages_mentions; {} once deleted (20261215170000)
  photo_path text,                                    -- <group_id>/<author_id>/<uuid>.jpg in bucket 'chat-photos' (20261222130000)
  photo_width int,
  photo_height int,
  constraint group_messages_body_valid check (
    (deleted_at is null and char_length(body) between (case when photo_path is null then 1 else 0 end) and 2000)
    or (deleted_at is not null and body = '')
  ),
  constraint group_messages_photo_valid check (
    (photo_path is null and photo_width is null and photo_height is null)
    or (deleted_at is null and photo_path is not null
        and photo_width is not null and photo_width between 1 and 10000
        and photo_height is not null and photo_height between 1 and 10000)
  )
);

create index idx_group_messages_group_created on public.group_messages (group_id, created_at desc, id desc);
create index idx_group_messages_author_created on public.group_messages (author_id, created_at);
create unique index group_messages_photo_path_key on public.group_messages (photo_path) where photo_path is not null;

create table public.group_chat_reads (
  group_id uuid not null references public.groups(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  last_read_at timestamptz,
  muted boolean not null default false,
  chat_open_until timestamptz,
  updated_at timestamptz not null default now(),
  primary key (group_id, user_id)
);

create index idx_group_chat_reads_user on public.group_chat_reads (user_id);

-- Groups a member hid from their own list (migration 20261222114500, specs/archive-group.md).
-- Keep group_members as the only foreign key: one to groups or profiles as well makes PostgREST
-- see a join table, and the apps' group_members -> groups(...) / profiles(...) selects ambiguous.
create table public.group_archives (
  group_id uuid not null,
  user_id uuid not null default auth.uid(),
  archived_at timestamptz not null default now(),
  primary key (group_id, user_id),
  constraint group_archives_member_fkey foreign key (group_id, user_id)
    references public.group_members (group_id, user_id) on delete cascade
);
create index idx_group_archives_user on public.group_archives (user_id);

-- Members of recently deleted groups (migration 20261228100000, specs/deleted-groups.md): delete_group moves
-- the group_members rows here, restore_group moves them back. No client access. No foreign key to
-- profiles, see groups.deleted_by.
create table if not exists public.deleted_group_members (
  id bigint primary key,                    -- the group_members id, put back on restore
  group_id uuid not null references public.groups(id) on delete cascade,
  user_id uuid not null,
  nickname text,
  status text,
  archived_at timestamptz,                  -- the member's group_archives row, if any
  unique (group_id, user_id)
);
create index if not exists idx_deleted_group_members_user on public.deleted_group_members (user_id);
alter table public.deleted_group_members enable row level security;
revoke all on public.deleted_group_members from public, anon, authenticated;

-- Photos of groups that are gone for good. SQL can't remove files from Storage, so the edge function
-- purge-files does and then clears the rows.
create table if not exists public.file_purge_queue (
  bucket_id text not null,
  path text not null,
  created_at timestamptz not null default now(),
  primary key (bucket_id, path)
);
alter table public.file_purge_queue enable row level security;
revoke all on public.file_purge_queue from public, anon, authenticated;
grant select, delete on public.file_purge_queue to service_role;

-- Reactions (migration 20261215170000, specs/reactions-mentions.md). Written directly via PostgREST:
-- RLS + *_reactions_before_insert (caller, group_id, created_at, membership; no reactions on deleted messages).
-- Palette (spec R1): thumbs up, red heart (with VS16), tears of joy, open mouth, crying, party popper.
create table public.expense_comment_reactions (
  comment_id bigint not null references public.expense_comments(id) on delete cascade,
  user_id uuid not null default auth.uid()
    constraint expense_comment_reactions_user_id_fkey references public.profiles(id),
  emoji text not null
    constraint expense_comment_reactions_emoji_valid
    check (emoji in (U&'\+01F44D', U&'\2764\FE0F', U&'\+01F602', U&'\+01F62E', U&'\+01F622', U&'\+01F389')),
  group_id uuid not null references public.groups(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id, emoji)
);
create index idx_expense_comment_reactions_group on public.expense_comment_reactions (group_id);
create index idx_expense_comment_reactions_user on public.expense_comment_reactions (user_id);

create table public.group_message_reactions (
  message_id bigint not null references public.group_messages(id) on delete cascade,
  user_id uuid not null default auth.uid()
    constraint group_message_reactions_user_id_fkey references public.profiles(id),
  emoji text not null
    constraint group_message_reactions_emoji_valid
    check (emoji in (U&'\+01F44D', U&'\2764\FE0F', U&'\+01F602', U&'\+01F62E', U&'\+01F622', U&'\+01F389')),
  group_id uuid not null references public.groups(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, emoji)
);
create index idx_group_message_reactions_group on public.group_message_reactions (group_id);
create index idx_group_message_reactions_user on public.group_message_reactions (user_id);

create table public.group_chat_push_queue (
  recipient_id uuid not null references public.profiles(id) on delete cascade,
  group_id uuid not null references public.groups(id) on delete cascade,
  message_count int not null default 1,
  first_message_id bigint,
  last_message_id bigint,
  payload jsonb not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (recipient_id, group_id)
);

create index idx_group_chat_push_queue_group on public.group_chat_push_queue (group_id);

create table public.push_tokens (
  token text primary key,                             -- APNs hex / FCM / Expo token (20261210140000)
  user_id uuid not null references public.profiles(id) on delete cascade,
  updated_at timestamptz not null default now(),
  platform text not null default 'expo',              -- 'ios' | 'android' | 'expo'
  apns_env text,                                      -- 'sandbox' | 'production' for ios, else null
  constraint push_tokens_platform_valid check (platform in ('ios', 'android', 'expo')),
  constraint push_tokens_apns_env_valid check (
    (platform = 'ios' and apns_env is not null and apns_env in ('sandbox', 'production'))
    or (platform <> 'ios' and apns_env is null)),
  constraint push_tokens_token_shape check (
    case platform
      when 'ios' then token ~ '^[0-9a-f]{64,200}$'
      when 'android' then token ~ '^[A-Za-z0-9:_-]+$' and length(token) between 20 and 4096
      else token ~ '^Expo(nent)?PushToken\[[^]]{1,200}\]$'
    end)
);

-- Translations of notification titles/sentences for push (20261209120000). Server-only: RLS on, no
-- policies, no anon/authenticated privileges. Seeded by the migration from shared/i18n/strings.json
-- (supabase/scripts/gen_notification_strings.py); English = the key, not stored.
create table public.notification_strings (
  key text not null,
  locale text not null,
  value text not null,
  primary key (key, locale)
);

create table public.fx_rates (
  currency text primary key,
  rate_to_usd numeric not null,
  updated_at timestamptz not null default now()
);

create table public.fx_rate_requests (
  request_id bigint primary key,                      -- pg_net request id
  requested_at timestamptz not null default now()
);

create table public.account_deletion_attempts (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  attempted_at timestamptz not null default now()
);

-- How people like to be paid (migration 20261210120000, specs/pay-links.md). Public handles only, never
-- bank data. Own rows via PostgREST (RLS + column grants: insert kind/handle/sort_order, update
-- handle/sort_order); others read through get_payment_methods(target). Cleared when the profile is
-- anonymized by delete_my_account (trigger profiles_clear_payment_methods).
create table public.payment_methods (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  kind text not null
    constraint payment_methods_kind_valid check (kind in ('venmo', 'cashapp', 'paypal')),
  handle text not null,
  sort_order int not null default 0
    constraint payment_methods_sort_order_valid check (sort_order >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint payment_methods_user_kind_key unique (user_id, kind),
  constraint payment_methods_handle_valid check (public._payment_handle_ok(kind, handle))
);


-- ───────────────────────────── RLS ─────────────────────────────
-- RLS is enabled on every table. Policy helpers are SECURITY DEFINER (no RLS recursion) and are
-- executable by `authenticated` only; definitions are under Functions.
alter table public.profiles enable row level security;
alter table public.groups enable row level security;
alter table public.group_members enable row level security;
alter table public.expenses enable row level security;
alter table public.expense_splits enable row level security;
alter table public.recurring_expenses enable row level security;
alter table public.friends enable row level security;
alter table public.payment_methods enable row level security;
alter table public.notifications enable row level security;
alter table public.expense_comments enable row level security;
alter table public.group_activity enable row level security;
alter table public.group_messages enable row level security;
alter table public.group_chat_reads enable row level security;
alter table public.group_chat_push_queue enable row level security;
alter table public.group_archives enable row level security;
alter table public.expense_comment_reactions enable row level security;
alter table public.group_message_reactions enable row level security;
alter table public.push_tokens enable row level security;
alter table public.fx_rates enable row level security;
alter table public.fx_rate_requests enable row level security;
alter table public.account_deletion_attempts enable row level security;
alter table public.notification_strings enable row level security;

-- profiles (readable by every signed-in user: needed for friend search)
create policy "Allow users to read profiles" on public.profiles for select to authenticated using (true);
create policy "Users update own profile" on public.profiles for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));
create policy "userauth" on public.profiles for insert to authenticated with check ((select auth.uid()) = id);

-- groups: creator or anyone with a membership row (pending invitees see the name); nobody once deleted
create policy "Members and invitees read groups" on public.groups for select to authenticated
  using (deleted_at is null and (created_by = (select auth.uid()) or public._has_group_membership(id)));
create policy "Users create their own groups" on public.groups for insert to authenticated
  with check (created_by = (select auth.uid()) and is_direct = false
              and deleted_at is null and deleted_by is null);
create policy "Owner updates group" on public.groups for update to authenticated
  using (created_by = (select auth.uid()) and deleted_at is null)
  with check (created_by = (select auth.uid()) and deleted_at is null);
-- no delete policy: delete_group only (20261228100000)
-- column grant: authenticated may UPDATE only (name, description, invite_code, default_currency)

-- group_members
create policy "Read own memberships and fellow members" on public.group_members for select to authenticated
  using (user_id = (select auth.uid()) or public._is_group_member(group_id, (select auth.uid())));
create policy "Creator joins, members invite friends" on public.group_members for insert to authenticated
  with check (
    (user_id = (select auth.uid()) and status = 'accepted' and public._is_group_owner(group_id))
    or (status = 'pending' and user_id <> (select auth.uid()) and not public._is_direct_group(group_id)
        and (public._is_group_owner(group_id) or public._is_group_member(group_id, (select auth.uid())))
        and public._friend_status((select auth.uid()), user_id) = 'accepted'));
create policy "Users update their own membership" on public.group_members for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()) and status in ('pending', 'accepted'));
-- Accepted members leave through leave_group (20261215120000); this only covers declining an invite
-- and the owner removing someone else.
create policy "Decline an invite, or owner removes" on public.group_members for delete to authenticated
  using ((user_id = (select auth.uid()) and coalesce(status, 'pending') <> 'accepted')
         or (user_id <> (select auth.uid()) and public._is_group_owner(group_id)));
-- column grant: authenticated may UPDATE only (status, nickname)

-- expenses / expense_splits: read for accepted members; no write policies (RPCs only)
create policy "Group members read expenses" on public.expenses for select to authenticated
  using (group_id in (select public._my_group_ids()));
create policy "Group members read expense splits" on public.expense_splits for select to authenticated
  using (expenses_id in (select public._my_expense_ids()));

-- friends
create policy "Users read their own friendships" on public.friends for select to authenticated
  using (user_id = (select auth.uid()) or friend_id = (select auth.uid()));
create policy "Users send requests and reciprocate" on public.friends for insert to authenticated
  with check (user_id = (select auth.uid()) and friend_id <> (select auth.uid())
    and (status = 'pending' or (status = 'accepted' and public._friend_status(friend_id, (select auth.uid())) = 'accepted')));
create policy "Recipient accepts" on public.friends for update to authenticated
  using (user_id = (select auth.uid()) or friend_id = (select auth.uid()))
  with check (status = 'accepted' and (friend_id = (select auth.uid())
    or (user_id = (select auth.uid()) and public._friend_status(friend_id, (select auth.uid())) = 'accepted')));
create policy "Either side removes a friendship" on public.friends for delete to authenticated
  using (user_id = (select auth.uid()) or friend_id = (select auth.uid()));
-- column grant: authenticated may UPDATE only (status)

-- notifications
create policy "Users can read own notifications" on public.notifications for select to authenticated
  using ((select auth.uid()) = user_id
         and (group_id is null or group_id not in (select public._my_deleted_group_ids())));
create policy "Users notify people they share a group with" on public.notifications for insert to authenticated
  with check (sender_id = (select auth.uid()) and user_id <> (select auth.uid())
    and type in ('settlement', 'reminder') and char_length(message) <= 500
    and group_id is not null   -- required since 20261123130000
    and ((kind is null and params is null) or (kind = type))   -- old apps, or 'settlement'/'reminder' (20261209120000)
    and public._is_group_member(group_id, (select auth.uid())) and public._is_group_member(group_id, user_id));
create policy "Users update own notifications" on public.notifications for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Users can delete own notifications" on public.notifications for delete to authenticated using ((select auth.uid()) = user_id);

-- expense_comments: members read; authors post, edit (body only) and delete their own
create policy "Members read comments" on public.expense_comments for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid()))
         and author_id not in (select b.blocked_id from public.user_blocks b where b.blocker_id = (select auth.uid())));  -- 20261228130000
create policy "Members post own comments" on public.expense_comments for insert to authenticated
  with check (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
create policy "Authors edit own comments" on public.expense_comments for update to authenticated
  using (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())))
  with check (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
create policy "Authors delete own comments" on public.expense_comments for delete to authenticated
  using (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

-- grants: anon none
grant select, insert, delete on public.expense_comments to authenticated;
grant update (body, mentions) on public.expense_comments to authenticated;

-- group_activity: members read; no client writes (20261215180000)
create policy "Members read group activity" on public.group_activity for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));
grant select on public.group_activity to authenticated;

-- group_messages: members read; authors post and edit (body, mentions); no client delete (soft delete via RPC)
-- group_chat_reads: own rows readable; group_chat_push_queue: no policies, no grants
create policy "Members read group messages" on public.group_messages for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid()))
         and author_id not in (select b.blocked_id from public.user_blocks b where b.blocker_id = (select auth.uid())));  -- 20261228130000
create policy "Members post own group messages" on public.group_messages for insert to authenticated
  with check (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
create policy "Authors edit own group messages" on public.group_messages for update to authenticated
  using (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())))
  with check (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

create policy "Users read own chat state" on public.group_chat_reads for select to authenticated
  using (user_id = (select auth.uid()));

-- grants: anon none; queue none
grant select, insert on public.group_messages to authenticated;
grant update (body, mentions) on public.group_messages to authenticated;
grant select on public.group_chat_reads to authenticated;

-- group_archives: own rows only; accepted members of normal groups add; no update
create policy "Users read own archived groups" on public.group_archives for select to authenticated
  using (user_id = (select auth.uid()));
create policy "Members archive a group for themselves" on public.group_archives for insert to authenticated
  with check (user_id = (select auth.uid())
              and public._is_group_member(group_id, (select auth.uid()))
              and not public._is_direct_group(group_id));
create policy "Users unarchive own groups" on public.group_archives for delete to authenticated
  using (user_id = (select auth.uid()));
grant select, delete on public.group_archives to authenticated;
grant insert (group_id, user_id) on public.group_archives to authenticated;

-- expense_comment_reactions / group_message_reactions: members read; add and remove their own; no update
create policy "Members read comment reactions" on public.expense_comment_reactions for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));

create policy "Members add own comment reactions" on public.expense_comment_reactions for insert to authenticated
  with check (user_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

create policy "Members remove own comment reactions" on public.expense_comment_reactions for delete to authenticated
  using (user_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

create policy "Members read message reactions" on public.group_message_reactions for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));

create policy "Members add own message reactions" on public.group_message_reactions for insert to authenticated
  with check (user_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

create policy "Members remove own message reactions" on public.group_message_reactions for delete to authenticated
  using (user_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
grant select, insert, delete on public.expense_comment_reactions to authenticated;
grant select, insert, delete on public.group_message_reactions to authenticated;

-- payment_methods: own rows only; others read through get_payment_methods()
create policy "Users read own payment methods" on public.payment_methods for select to authenticated
  using (user_id = (select auth.uid()));
create policy "Users add own payment methods" on public.payment_methods for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy "Users edit own payment methods" on public.payment_methods for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Users remove own payment methods" on public.payment_methods for delete to authenticated
  using (user_id = (select auth.uid()));
-- grants: anon none; authenticated select, delete; insert (kind, handle, sort_order); update (handle, sort_order)
grant select, delete on public.payment_methods to authenticated;
grant insert (kind, handle, sort_order) on public.payment_methods to authenticated;
grant update (handle, sort_order) on public.payment_methods to authenticated;

-- push_tokens, fx_rates
create policy "Users manage their own push tokens" on public.push_tokens for all to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Signed-in users read exchange rates" on public.fx_rates for select to authenticated using (true);

-- recurring_expenses: members read and stop them; created only by create_expense_with_splits
create policy "Group members read recurring expenses" on public.recurring_expenses for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));
create policy "Group members stop recurring expenses" on public.recurring_expenses for delete to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));

-- fx_rate_requests, account_deletion_attempts: RLS on, no policies (only SECURITY DEFINER functions touch them).

-- ───────────────────────────── Storage ─────────────────────────────
-- Bucket 'receipts' (private). Object path: <group_id>/<uuid>.jpg
-- Limits (migration 20261123120000): file_size_limit 5 MB, allowed_mime_types {image/jpeg}.
-- Members, or the caller of delete_group for that group's photos: Storage's delete needs the row
-- visible too (migrations/20261126130000).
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
create policy "Group members upload receipts" on storage.objects for insert to authenticated
  with check (bucket_id = 'receipts'
    and name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$'
    and exists (select 1 from group_members gm where gm.group_id::text = (storage.foldername(objects.name))[1] and gm.user_id = auth.uid() and gm.status = 'accepted'));
-- Members, or the caller of delete_group for that group's photos (receipt_deletions).
create policy "Group members delete receipts" on storage.objects for delete to authenticated
  using (
    bucket_id = 'receipts'
    and (
      exists (select 1 from public.group_members gm
              where gm.group_id::text = (storage.foldername(objects.name))[1]
                and gm.user_id = auth.uid() and gm.status = 'accepted')
      or public._may_delete_receipt(objects.name)
    )
  );

-- Bucket 'chat-photos' (private, 5 MB, image/jpeg; migration 20261222130000).
-- Object path: <group_id>/<author_id>/<uuid>.jpg
create policy "Members read chat photos" on storage.objects for select to authenticated
  using (bucket_id = 'chat-photos' and public._may_read_chat_photo(name));
create policy "Members upload own chat photos" on storage.objects for insert to authenticated
  with check (
    bucket_id = 'chat-photos'
    and name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$'
    and (storage.foldername(name))[2] = (select auth.uid())::text
    and exists (select 1 from public.group_members gm
                where gm.group_id::text = (storage.foldername(objects.name))[1]
                  and gm.user_id = (select auth.uid()) and gm.status = 'accepted')
  );
create policy "Users remove noted chat photos" on storage.objects for delete to authenticated
  using (bucket_id = 'chat-photos' and public._may_remove_chat_photo(name));


-- ───────────────────────────── Realtime ─────────────────────────────
-- Publication supabase_realtime: groups, group_members, expenses, expense_splits, notifications, expense_comments, group_messages, expense_comment_reactions, group_message_reactions

-- ───────────────────────────── Cron (pg_cron) ─────────────────────────────
-- request-fx-rates            45 5 * * *   select public.request_fx_rates()
-- process-recurring-expenses  0 6 * * *    select public.store_fx_rates(); select public.process_recurring_expenses();
-- flush-group-chat-pushes     * * * * *    select public.flush_group_chat_pushes()   (20261210140000)
-- purge-deleted-groups        30 6 * * *   select public.purge_deleted_groups(); select public.request_file_purge();   (20261228100000)
-- purge-content-reports       20 6 * * *   select public.purge_content_reports()   (20261228130000)

-- ───────────────────────────── Triggers ─────────────────────────────
-- create trigger notifications_send_push after insert on public.notifications
--   for each row execute function send_push_for_notification();
-- create trigger notifications_reminder_limit before insert on public.notifications
--   for each row execute function enforce_reminder_limit();   -- one reminder / sender / recipient / group / 24h
-- create trigger notifications_fill_client_params before insert on public.notifications
--   for each row when (new.kind in ('settlement', 'reminder')) execute function fill_client_notification_params();  -- rebuilds params + message, 'Invalid notification' (22023)
-- create trigger notifications_settlement_limit before insert on public.notifications
--   for each row execute function enforce_settlement_notice_limit();  -- one settlement notice / sender / recipient / 8h
-- create trigger expense_comments_before_write before insert or update on public.expense_comments
--   for each row execute function expense_comments_before_write();   -- trim/validate body, fill group_id/created_at/edited_at
-- create trigger expense_comments_notify after insert on public.expense_comments
--   for each row execute function notify_expense_comment();          -- payer + share>0, never blocks the comment
-- create trigger expense_comments_cleanup_notifications after delete on public.expense_comments
--   for each row execute function cleanup_expense_comment_notifications();
-- create trigger group_messages_before_write before insert or update on public.group_messages
--   for each row execute function group_messages_before_write();    -- membership, trim/validate, rate limit (GC429), soft delete
-- create trigger group_messages_queue_push after insert on public.group_messages
--   for each row execute function group_messages_queue_push();      -- one pending push per recipient and group (not mentioned users), never blocks
-- create trigger group_messages_mentions before insert or update on public.group_messages
--   for each row execute function group_messages_mentions();        -- normalize mentions (after before_write by name)
-- create trigger group_messages_after_write after insert or update on public.group_messages
--   for each row execute function group_messages_after_write();     -- chat_mention rows; soft delete drops reactions + mention rows
-- create trigger expense_comments_mentions before insert or update on public.expense_comments
--   for each row execute function expense_comments_mentions();      -- normalize mentions
-- create trigger expense_comments_notify_mentions after insert or update of mentions on public.expense_comments
--   for each row execute function notify_expense_comment_mentions(); -- comment_mention rows (added), delete removed
-- create trigger expense_comment_reactions_before_insert before insert on public.expense_comment_reactions
--   for each row execute function expense_comment_reactions_before_insert();
-- create trigger group_message_reactions_before_insert before insert on public.group_message_reactions
--   for each row execute function group_message_reactions_before_insert();
-- create trigger groups_note_chat_photos before delete on public.groups
--   for each row execute function groups_note_chat_photos();        -- chat photos to remove from Storage, for the caller
-- create trigger group_members_not_deleted before insert on public.group_members
--   for each row execute function group_members_not_deleted();      -- nobody joins a deleted group
-- create trigger group_members_rotate_invite after delete on public.group_members
--   for each row execute function rotate_invite_on_member_removal();  -- removed by someone else -> new invite code
-- create trigger group_members_stop_repeats after delete on public.group_members
--   for each row when (old.status = 'accepted') execute function group_members_stop_repeats();
-- create trigger expenses_check_money before insert or update of amount, currency, category, payers on public.expenses
--   for each row execute function expenses_check_money();
-- create trigger expense_splits_check_money before insert or update of amount_owed on public.expense_splits
--   for each row execute function expense_splits_check_money();
-- create trigger payment_methods_before_update before update on public.payment_methods
--   for each row execute function payment_methods_before_update();   -- stamps updated_at, keeps id/user_id/created_at
-- create trigger profiles_clear_payment_methods after update of full_name, username on public.profiles
--   for each row when (new.full_name = 'Deleted user' and new.username is null
--     and (old.full_name is distinct from new.full_name or old.username is not null))
--   execute function _clear_payment_methods_on_delete();            -- delete_my_account anonymizes, never deletes, the profile
-- chat safety (20261228130000):
-- create trigger notifications_drop_blocked before insert on public.notifications
--   for each row execute function notifications_drop_blocked();
-- create trigger group_chat_push_queue_drop_blocked before insert on public.group_chat_push_queue
--   for each row execute function group_chat_push_queue_drop_blocked();
-- create trigger friends_refuse_blocked before insert or update on public.friends
--   for each row execute function friends_refuse_blocked();
-- create trigger group_messages_refuse_blocked before insert on public.group_messages
--   for each row execute function group_messages_refuse_blocked();
-- create trigger expenses_refuse_blocked before insert on public.expenses
--   for each row execute function expenses_refuse_blocked();
-- create trigger group_messages_offensive_text before insert or update on public.group_messages
--   for each row execute function refuse_offensive_text('body');
-- create trigger expense_comments_offensive_text before insert or update on public.expense_comments
--   for each row execute function refuse_offensive_text('body');
-- create trigger groups_offensive_text before insert or update on public.groups
--   for each row execute function refuse_offensive_text('name', 'description');
-- create trigger profiles_offensive_text before insert or update on public.profiles
--   for each row execute function refuse_offensive_text('full_name', 'username');
-- create trigger expenses_offensive_text before insert or update on public.expenses
--   for each row execute function refuse_offensive_text('description', 'note');
-- create trigger recurring_expenses_offensive_text before insert or update on public.recurring_expenses
--   for each row execute function refuse_offensive_text('description', 'note');
-- create trigger profiles_clear_safety_data after update of full_name, username on public.profiles
--   for each row when (new.full_name = 'Deleted user' and new.username is null and (old.full_name is distinct from new.full_name or old.username is not null)) execute function _clear_safety_data_on_delete();

-- ───────────────────────────── Functions (RPC) ─────────────────────────────

-- Policy helpers answer only what the caller could already read (migration 20261123120000):
-- they are callable over /rest/v1/rpc, so they must not reveal other people's friendships or
-- memberships.

-- Creator, any payer or owner, and still an accepted member of the group.
create or replace function public._can_manage_expense(p_expense_id bigint)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (
    select 1 from public.expenses e
    join public.groups g on g.id = e.group_id
    where e.id = p_expense_id
      and (e.created_by = auth.uid() or e.paid_by = auth.uid() or g.created_by = auth.uid()
           or e.payers @> jsonb_build_array(jsonb_build_object('user_id', auth.uid())))
      and public._is_group_member(e.group_id, auth.uid())
  );
$function$;

-- p_user is an accepted member of p_group. Answers only for the caller themself or for groups
-- the caller is an accepted member of; false otherwise.
create or replace function public._is_group_member(p_group uuid, p_user uuid)
 returns boolean language sql stable security definer set search_path to 'public'
as $function$
  select exists (
    select 1 from public.group_members
    where group_id = p_group and user_id = p_user and status = 'accepted'
  )
  and (
    p_user = auth.uid()
    or exists (
      select 1 from public.group_members
      where group_id = p_group and user_id = auth.uid() and status = 'accepted'
    )
  );
$function$;

-- Caller has a membership row in the group, in any status (pending invite or accepted).
create or replace function public._has_group_membership(p_group uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1 from public.group_members
    where group_id = p_group and user_id = auth.uid()
  );
$$;

create or replace function public._is_group_owner(p_group uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (select 1 from public.groups
                 where id = p_group and created_by = auth.uid() and deleted_at is null);
$$;

-- Answers only for the owner or someone with a membership row; false otherwise.
create or replace function public._is_direct_group(p_group uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select coalesce((
    select g.is_direct from public.groups g
    where g.id = p_group
      and (g.created_by = auth.uid()
           or exists (select 1 from public.group_members m where m.group_id = g.id and m.user_id = auth.uid()))
  ), false);
$$;

-- Status of the friends row p_from -> p_to, or null if there is none. Answers only when the
-- caller is p_from or p_to.
create or replace function public._friend_status(p_from uuid, p_to uuid)
returns text language sql stable security definer set search_path to 'public'
as $$
  select status from public.friends
  where user_id = p_from and friend_id = p_to
    and auth.uid() in (p_from, p_to);
$$;

-- Caller and p_other are both accepted members of at least one group.
create or replace function public._shares_group_with(p_other uuid)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1
    from public.group_members mine
    join public.group_members theirs on theirs.group_id = mine.group_id
    where mine.user_id = auth.uid() and mine.status = 'accepted'
      and theirs.user_id = p_other and theirs.status = 'accepted'
  );
$$;

-- The caller's own groups and expenses, looked up once per query by the read policies on expenses and
-- expense_splits (migrations/20261226120000).
create or replace function public._my_group_ids()
returns setof uuid language sql stable security definer set search_path to 'public'
as $$
  select group_id from public.group_members
  where user_id = auth.uid() and status = 'accepted';
$$;

create or replace function public._my_expense_ids()
returns setof bigint language sql stable security definer set search_path to 'public'
as $$
  select e.id from public.expenses e
  join public.group_members m on m.group_id = e.group_id
  where m.user_id = auth.uid() and m.status = 'accepted';
$$;

create or replace function public._can_view_expense(p_expense_id bigint)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (
    select 1 from public.expenses e
    where e.id = p_expense_id and public._is_group_member(e.group_id, auth.uid())
  );
$$;

-- Rejects null/non-positive amounts, split rows without a person, negative splits and the same
-- person twice (migrations/20261126120000). Called by the two expense RPCs.
create or replace function public._valid_receipt_path(p_group uuid, p_path text)
returns boolean
language sql
immutable
set search_path to 'public'
as $$
  select p_path is null
    or (p_group is not null
        and p_path ~* ('^' || p_group::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$'));
$$;
create or replace function public._check_expense_input(p_amount numeric, p_splits jsonb)
returns void
language plpgsql
stable
set search_path to 'public'
as $$
begin
  if p_amount is null or p_amount <= 0 then
    raise exception 'The amount must be a positive number';
  end if;
  if exists (select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s where s.user_id is null) then
    raise exception 'Every split needs a person';
  end if;
  if exists (select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
             where s.amount_owed is null or s.amount_owed < 0) then
    raise exception 'Split amounts must be zero or more';
  end if;
  if exists (select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
             group by s.user_id having count(*) > 1) then
    raise exception 'Each person can appear only once in a split';
  end if;
end;
$$;

revoke execute on function public._check_expense_input(numeric, jsonb) from public, anon, authenticated;

-- Several people paying for one expense (migrations/20261222140000_multiple_payers.sql,
-- specs/multiple-payers.md). Backs CHECK expenses_payers_valid: two or more distinct people,
-- positive amounts that add up to the expense exactly, the main payer among them.
create or replace function public._payers_ok(p_payers jsonb, p_amount numeric, p_paid_by uuid)
returns boolean
language sql
immutable
set search_path to 'public'
as $function$
  select coalesce(
    count(*) >= 2
    and count(*) = count(distinct (p ->> 'user_id')::uuid)
    and bool_and((p ->> 'amount_paid')::numeric > 0)
    and sum((p ->> 'amount_paid')::numeric) = p_amount
    and bool_or((p ->> 'user_id')::uuid = p_paid_by), false)
  from jsonb_array_elements(case when jsonb_typeof(p_payers) = 'array' then p_payers else '[]'::jsonb end) p;
$function$;

-- Checks p_expense's payers and returns them as saved (lowercase ids, amounts as text), or null
-- when paid_by paid it all.
create or replace function public._normalize_payers(p_expense public.expenses)
returns jsonb
language plpgsql
stable
set search_path to 'public'
as $function$
declare
  v_payers jsonb;
begin
  if p_expense.payers is null or jsonb_typeof(p_expense.payers) = 'null' then
    return null;
  end if;
  if jsonb_typeof(p_expense.payers) <> 'array' then
    raise exception 'The payers must be a list';
  end if;
  select jsonb_agg(jsonb_build_object('user_id', (p.value ->> 'user_id')::uuid,
                                      'amount_paid', trim_scale((p.value ->> 'amount_paid')::numeric)::text)
                   order by p.ordinality)
    into v_payers
  from jsonb_array_elements(p_expense.payers) with ordinality p;
  if not public._payers_ok(v_payers, p_expense.amount, p_expense.paid_by) then
    raise exception 'The amounts paid must be positive, from different people, and add up to the total';
  end if;
  if coalesce(p_expense.is_pending, false) then
    raise exception 'A pending expense can have only one payer';
  end if;
  if coalesce(p_expense.category, 'general') = 'settlement' then
    raise exception 'A settlement can have only one payer';
  end if;
  return v_payers;
end;
$function$;

revoke execute on function public._normalize_payers(public.expenses) from public, anon, authenticated;

-- Who owes whom for one expense with several payers (rule 4). Everyone's position is paid minus
-- share; debtors pay creditors, largest first on both sides (ties: saved order), until both sides
-- are used up. Laid end to end, each side covers the same length, so what a debtor pays a creditor
-- is where their stretches overlap: exact, no rounding.
-- p_shares: [{user_id, amount_owed}] in split order.
create or replace function public._multi_payer_debts(p_payers jsonb, p_shares jsonb)
returns table (debtor_id uuid, creditor_id uuid, amount numeric)
language sql
immutable
set search_path to 'public'
as $function$
  with paid as (
    select (p.value ->> 'user_id')::uuid as user_id, (p.value ->> 'amount_paid')::numeric as amount, p.ordinality as ord
    from jsonb_array_elements(p_payers) with ordinality p
  ),
  share as (
    select (s.value ->> 'user_id')::uuid as user_id, (s.value ->> 'amount_owed')::numeric as amount, s.ordinality as ord
    from jsonb_array_elements(p_shares) with ordinality s
  ),
  pos as (
    select coalesce(paid.user_id, share.user_id) as user_id,
           coalesce(paid.amount, 0) - coalesce(share.amount, 0) as net,
           paid.ord as paid_ord, share.ord as share_ord
    from paid full join share on share.user_id = paid.user_id
  ),
  creditors as (
    select user_id, net as len, sum(net) over (order by net desc, paid_ord) as hi from pos where net > 0
  ),
  debtors as (
    select user_id, -net as len, sum(-net) over (order by net, share_ord) as hi from pos where net < 0
  )
  select d.user_id, c.user_id, least(d.hi, c.hi) - greatest(d.hi - d.len, c.hi - c.len)
  from debtors d
  join creditors c on least(d.hi, c.hi) > greatest(d.hi - d.len, c.hi - c.len);
$function$;

revoke execute on function public._multi_payer_debts(jsonb, jsonb) from public, anon;
grant execute on function public._multi_payer_debts(jsonb, jsonb) to authenticated;  -- get_pair_debts is SECURITY INVOKER

-- Activity log writer (20261215180000, specs/activity-log.md).
-- Settlement: category 'settlement', or a legacy description starting with the money-wings emoji.
create or replace function public._is_settlement_expense(p_category text, p_description text)
returns boolean
language sql
immutable
set search_path to 'public'
as $function$
  select coalesce(p_category, '') = 'settlement' or coalesce(p_description, '') like chr(128184) || '%';
$function$;

-- One entry for p_expense (the row after the action; for 'deleted', the row being deleted).
-- p_old / p_old_splits: the row and its splits ({user_id: amount_owed}) before an edit.
-- The recipient of a settlement is the person with the largest share, read from p_splits
-- (the splits after the action) or, when null, from expense_splits.
-- Never raises: the expense change must not fail because of the log.
create or replace function public._log_expense_activity(
  p_action text,
  p_expense public.expenses,
  p_actor uuid,
  p_old public.expenses default null,
  p_old_splits jsonb default null,
  p_splits jsonb default null,
  p_recurring boolean default false)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_settlement boolean;
  v_shares jsonb;
  v_recipient uuid;
  v_changes text[] := '{}';
begin
  begin
    v_settlement := public._is_settlement_expense(p_expense.category, p_expense.description);
    if p_splits is not null then
      select coalesce(jsonb_object_agg(s.user_id::text, s.amount_owed), '{}'::jsonb) into v_shares
      from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;
    else
      select coalesce(jsonb_object_agg(sp.user_id::text, sp.amount_owed), '{}'::jsonb) into v_shares
      from public.expense_splits sp where sp.expenses_id = p_expense.id;
    end if;
    if v_settlement then
      select (e.key)::uuid into v_recipient from jsonb_each_text(v_shares) e
      order by (e.value)::numeric desc, e.key limit 1;
    end if;

    if p_action = 'edited' then
      if p_old.amount is distinct from p_expense.amount or p_old.currency is distinct from p_expense.currency then
        v_changes := v_changes || 'amount'::text;
      end if;
      if p_old.description is distinct from p_expense.description then
        v_changes := v_changes || 'description'::text;
      end if;
      if p_old.paid_by is distinct from p_expense.paid_by or p_old.payers is distinct from p_expense.payers then
        v_changes := v_changes || 'payer'::text;
      end if;
      if (select coalesce(jsonb_object_agg(e.key, (e.value)::numeric), '{}'::jsonb)
          from jsonb_each_text(coalesce(p_old_splits, '{}'::jsonb)) e)
         is distinct from
         (select coalesce(jsonb_object_agg(e.key, (e.value)::numeric), '{}'::jsonb)
          from jsonb_each_text(v_shares) e) then
        v_changes := v_changes || 'split'::text;
      end if;
      if p_old.category is distinct from p_expense.category then
        v_changes := v_changes || 'category'::text;
      end if;
      if p_old.receipt_path is distinct from p_expense.receipt_path then
        v_changes := v_changes || 'receipt'::text;
      end if;
      if p_old.note is distinct from p_expense.note then
        v_changes := v_changes || 'note'::text;  -- specs/expense-notes.md
      end if;
      if cardinality(v_changes) = 0 then
        return;  -- saved unchanged: nothing to log
      end if;
    end if;

    insert into public.group_activity (group_id, expense_id, actor_id, action, is_settlement, is_pending,
                                       is_recurring, description, amount, currency, old_amount, old_currency,
                                       old_description, payer_id, recipient_id, changes)
    values (p_expense.group_id, p_expense.id, p_actor, p_action, v_settlement,
            p_action = 'added' and coalesce(p_expense.is_pending, false),
            p_recurring, p_expense.description, p_expense.amount, upper(coalesce(p_expense.currency, 'USD')),
            case when p_action = 'finalized' then p_old.amount
                 when 'amount' = any(v_changes) then p_old.amount end,
            case when p_action = 'finalized' or 'amount' = any(v_changes)
                 then upper(coalesce(p_old.currency, 'USD')) end,
            case when 'description' = any(v_changes) then p_old.description end,
            p_expense.paid_by, v_recipient, v_changes);
  exception when others then
    null;
  end;
end;
$function$;

revoke execute on function public._is_settlement_expense(text, text) from public, anon, authenticated;
revoke execute on function public._log_expense_activity(text, public.expenses, uuid, public.expenses, jsonb, jsonb, boolean)
  from public, anon, authenticated;

-- SECURITY DEFINER; checks caller, payer and split members are accepted group members.
-- Expense notifications carry kind 'expense_added' + params (20261209120000).
-- Trims a note (specs/expense-notes.md rule 2; blank becomes null) and rejects one over 1000 characters.
create or replace function public._clean_expense_note(p_note text)
returns text
language plpgsql
immutable
set search_path to 'public'
as $function$
declare
  v_note text := nullif(btrim(p_note, (select string_agg(chr(c), '') from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202, 8203, 8204, 8205, 8232, 8233, 8239, 8287, 8288, 12288, 65279]) c)), '');
begin
  if char_length(v_note) > 1000 then
    raise exception 'Notes can be at most 1000 characters.';
  end if;
  return v_note;
end;
$function$;
revoke execute on function public._clean_expense_note(text) from public, anon, authenticated;

create or replace function public.create_expense_with_splits(p_expense jsonb, p_splits jsonb, p_frequency text default null::text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_new public.expenses;
  v_expense public.expenses;
  v_split_total numeric;
  v_sender_name text;
  v_group_name text;
  v_is_direct boolean;
  v_pending boolean;
  v_payers jsonb;
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);
  perform public._check_expense_input(v_new.amount, p_splits);
  v_new.note := public._clean_expense_note(v_new.note);  -- specs/expense-notes.md

  if not public._is_group_member(v_new.group_id, auth.uid()) then
    raise exception 'You can only add expenses to groups you belong to';
  end if;
  if not public._is_group_member(v_new.group_id, v_new.paid_by) then
    raise exception 'The payer must be a member of this group';
  end if;
  if exists (
    select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
    where not public._is_group_member(v_new.group_id, s.user_id)
  ) then
    raise exception 'Everyone in the split must be a member of this group';
  end if;
  if not public._valid_receipt_path(v_new.group_id, v_new.receipt_path) then
    raise exception 'The receipt photo must belong to this group';
  end if;
  v_pending := coalesce(v_new.is_pending, false);
  if v_pending and p_frequency is not null then
    raise exception 'A pending expense can''t repeat';
  end if;
  if v_pending and coalesce(v_new.category, 'general') = 'settlement' then
    raise exception 'A settlement can''t be pending';
  end if;
  v_payers := public._normalize_payers(v_new);  -- specs/multiple-payers.md (20261222140000)
  if v_payers is not null and p_frequency is not null then
    raise exception 'An expense with several payers can''t repeat';
  end if;
  if exists (select 1 from jsonb_array_elements(coalesce(v_payers, '[]'::jsonb)) p
             where not public._is_group_member(v_new.group_id, (p ->> 'user_id')::uuid)) then
    raise exception 'Every payer must be a member of this group';
  end if;

  insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd, category, receipt_path,
                               is_pending, quoted_amount, payers, note)
  values (v_new.group_id, v_new.paid_by, v_new.description, v_new.amount, v_new.currency,
          v_new.exchange_rate_to_usd, coalesce(v_new.category, 'general'), v_new.receipt_path,
          v_pending, case when v_pending then v_new.amount end, v_payers, v_new.note)
  returning * into v_expense;

  insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select v_expense.id, s.user_id, s.amount_owed
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  select coalesce(sum(s.amount_owed), 0) into v_split_total
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  if abs(v_split_total - v_expense.amount) > 0.005 then
    raise exception 'Splits (%) do not add up to the expense amount (%)', v_split_total, v_expense.amount;
  end if;

  if p_frequency in ('weekly', 'monthly') then
    insert into public.recurring_expenses
      (group_id, created_by, paid_by, description, amount, currency, exchange_rate_to_usd, category, splits, frequency, next_run, note)
    values
      (v_expense.group_id, auth.uid(), v_expense.paid_by, v_expense.description, v_expense.amount, v_expense.currency,
       v_expense.exchange_rate_to_usd, v_expense.category, p_splits, p_frequency,
       case p_frequency when 'weekly' then current_date + 7 else (current_date + interval '1 month')::date end,
       v_expense.note);
  end if;

  -- Tell everyone who owes a share (except the person adding it). Settlements send their own message.
  -- Pending expenses (20261214120000) use kind 'expense_pending_added' and say "about".
  -- A failure here must never block saving the expense.
  -- kind 'expense_added' + params let the apps and push show it in the reader's language.
  if v_expense.category <> 'settlement' then
    begin
      select full_name into v_sender_name from public.profiles where id = auth.uid();
      select g.name, coalesce(g.is_direct, false) into v_group_name, v_is_direct
      from public.groups g where g.id = v_expense.group_id;
      insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
      select s.user_id, auth.uid(), 'expense',
             case when v_pending then 'expense_pending_added' else 'expense_added' end,
             format(case when v_pending
                         then '%s added "%s" (pending) ' || chr(8212) || ' your share will be about %s %s'
                         else '%s added "%s" ' || chr(8212) || ' your share is %s %s' end,
                    coalesce(v_sender_name, 'Someone'), v_expense.description,
                    trim(to_char(round(s.amount_owed, public._currency_decimals(v_expense.currency)),
                                 case when public._currency_decimals(v_expense.currency) = 0
                                      then 'FM999999999990' else 'FM999999990.00' end)),
                    upper(coalesce(v_expense.currency, 'USD'))),
             v_expense.group_id,
             jsonb_build_object(
               'sender', v_sender_name,
               'sender_id', auth.uid(),
               'expense_id', v_expense.id,
               'group_id', v_expense.group_id,
               'group_name', v_group_name,
               'is_direct', coalesce(v_is_direct, false),
               'description', v_expense.description,
               'amount', round(s.amount_owed, public._currency_decimals(v_expense.currency))::text,
               'currency', upper(coalesce(v_expense.currency, 'USD')))
      from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
      where s.user_id <> auth.uid() and s.amount_owed > 0;
    exception when others then
      null;
    end;
  end if;

  perform public._log_expense_activity('added', v_expense, auth.uid(), p_splits => p_splits);  -- specs/activity-log.md

  return to_jsonb(v_expense);
end;
$function$;

create or replace function public.update_expense_with_splits(p_expense_id bigint, p_expense jsonb, p_splits jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_new public.expenses;
  v_expense public.expenses;
  v_group uuid;
  v_split_total numeric;
  v_old public.expenses;
  v_old_splits jsonb;
  v_payers jsonb;
begin
  if auth.uid() is null or not public._can_manage_expense(p_expense_id) then
    raise exception 'Only the person who added it, the person who paid, or the group owner can edit this expense';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select group_id into v_group from public.expenses where id = p_expense_id;
  -- specs/activity-log.md: the row and shares before the edit, to log what changed.
  select * into v_old from public.expenses where id = p_expense_id;
  select coalesce(jsonb_object_agg(sp.user_id::text, sp.amount_owed), '{}'::jsonb) into v_old_splits
  from public.expense_splits sp where sp.expenses_id = p_expense_id;
  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);
  perform public._check_expense_input(v_new.amount, p_splits);
  v_new.note := public._clean_expense_note(v_new.note);  -- specs/expense-notes.md

  if not public._is_group_member(v_group, v_new.paid_by) then
    raise exception 'The payer must be a member of this group';
  end if;
  if exists (
    select 1 from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
    where not public._is_group_member(v_group, s.user_id)
  ) then
    raise exception 'Everyone in the split must be a member of this group';
  end if;
  if not public._valid_receipt_path(v_group, v_new.receipt_path) then
    raise exception 'The receipt photo must belong to this group';
  end if;

  -- specs/multiple-payers.md (20261222140000). No `payers` key: an app version that doesn't know
  -- about several payers. Keep them while they still fit; never drop them silently.
  if p_expense ? 'payers' then
    v_new.is_pending := v_old.is_pending;
    v_new.category := coalesce(v_new.category, v_old.category);
    v_payers := public._normalize_payers(v_new);
    if exists (select 1 from jsonb_array_elements(coalesce(v_payers, '[]'::jsonb)) p
               where not public._is_group_member(v_group, (p ->> 'user_id')::uuid)) then
      raise exception 'Every payer must be a member of this group';
    end if;
  elsif v_old.payers is not null then
    if v_new.amount is distinct from v_old.amount or v_new.paid_by is distinct from v_old.paid_by
       or upper(coalesce(v_new.currency, 'USD')) <> upper(coalesce(v_old.currency, 'USD')) then
      raise exception 'Several people paid for this expense. Update Xpenzes to change its amount, currency or payer.';
    end if;
    v_payers := v_old.payers;
  end if;

  update public.expenses set
    paid_by = v_new.paid_by,
    payers = v_payers,
    description = v_new.description,
    amount = v_new.amount,
    currency = v_new.currency,
    exchange_rate_to_usd = v_new.exchange_rate_to_usd,
    category = coalesce(v_new.category, expenses.category),
    receipt_path = coalesce(v_new.receipt_path, expenses.receipt_path),
    -- Builds from before notes don't send the key: keep the saved note (20261222120000).
    note = case when p_expense ? 'note' then v_new.note else expenses.note end,
    -- is_pending is never changed here (finalize_expense does that); while pending, the amount
    -- is the quote (20261214120000).
    quoted_amount = case when expenses.is_pending then v_new.amount else expenses.quoted_amount end
  where id = p_expense_id
  returning * into v_expense;

  delete from public.expense_splits where expenses_id = p_expense_id;

  insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select p_expense_id, s.user_id, s.amount_owed
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  select coalesce(sum(s.amount_owed), 0) into v_split_total
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  if abs(v_split_total - v_expense.amount) > 0.005 then
    raise exception 'Splits (%) do not add up to the expense amount (%)', v_split_total, v_expense.amount;
  end if;

  perform public._log_expense_activity('edited', v_expense, auth.uid(), p_old => v_old,
                                       p_old_splits => v_old_splits, p_splits => p_splits);  -- specs/activity-log.md

  return to_jsonb(v_expense);
end;
$function$;

-- Pending expenses (migrations/20261214120000_pending_expenses.sql, specs/pending-expenses.md).
-- Finalizes a pending expense: p_expense carries amount and exchange_rate_to_usd (money as text,
-- like the other RPCs); p_splits the new shares of exactly the same people. One-way.
create or replace function public.finalize_expense(p_expense_id bigint, p_expense jsonb, p_splits jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_old public.expenses;
  v_new public.expenses;
  v_expense public.expenses;
  v_split_total numeric;
  v_decimals int;
  v_sender_name text;
  v_group_name text;
  v_is_direct boolean;
  v_old_shares jsonb;
begin
  if auth.uid() is null or not public._can_manage_expense(p_expense_id) then
    raise exception 'Only the person who added it, the person who paid, or the group owner can finalize this expense';
  end if;
  select * into v_old from public.expenses where id = p_expense_id for update;
  if not v_old.is_pending then
    raise exception 'This expense is already final';
  end if;
  if p_splits is null or jsonb_typeof(p_splits) <> 'array' or jsonb_array_length(p_splits) = 0 then
    raise exception 'An expense needs at least one split';
  end if;

  select * into v_new from jsonb_populate_record(null::public.expenses, p_expense);
  perform public._check_expense_input(v_new.amount, p_splits);
  v_decimals := public._currency_decimals(v_old.currency);
  if round(v_new.amount, v_decimals) < 1 / power(10::numeric, v_decimals) then
    raise exception 'The amount must be at least one minor unit';
  end if;
  if not public._plausible_rate_to_usd(v_old.currency, v_new.exchange_rate_to_usd) then
    raise exception 'That conversion looks off. Check the charged amount.';
  end if;

  -- Same people as before: finalizing changes amounts only (who paid and who is in stays).
  if exists (
    (select s.user_id from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
     except
     select sp.user_id from public.expense_splits sp where sp.expenses_id = p_expense_id)
    union all
    (select sp.user_id from public.expense_splits sp where sp.expenses_id = p_expense_id
     except
     select s.user_id from jsonb_populate_recordset(null::public.expense_splits, p_splits) s)
  ) then
    raise exception 'Finalizing can''t change who''s in the split';
  end if;

  select coalesce(sum(s.amount_owed), 0) into v_split_total
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;
  if abs(v_split_total - v_new.amount) > 0.005 then
    raise exception 'Splits (%) do not add up to the expense amount (%)', v_split_total, v_new.amount;
  end if;

  -- Old shares {user_id: amount_owed}, for the notifications.
  select coalesce(jsonb_object_agg(sp.user_id::text, sp.amount_owed), '{}'::jsonb) into v_old_shares
  from public.expense_splits sp where sp.expenses_id = p_expense_id;

  update public.expenses set
    amount = v_new.amount,
    exchange_rate_to_usd = v_new.exchange_rate_to_usd,
    is_pending = false,
    finalized_at = now(),
    finalized_by = auth.uid()
  where id = p_expense_id
  returning * into v_expense;

  delete from public.expense_splits where expenses_id = p_expense_id;
  insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select p_expense_id, s.user_id, s.amount_owed
  from jsonb_populate_recordset(null::public.expense_splits, p_splits) s;

  -- Everyone with a share (except the finalizer): their balance changes now. Never blocks.
  begin
    select full_name into v_sender_name from public.profiles where id = auth.uid();
    select g.name, coalesce(g.is_direct, false) into v_group_name, v_is_direct
    from public.groups g where g.id = v_expense.group_id;
    insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
    select s.user_id, auth.uid(), 'expense', 'expense_finalized',
           format('%s finalized "%s" ' || chr(8212) || ' your share is %s %s',
                  coalesce(v_sender_name, 'Someone'), v_expense.description,
                  trim(to_char(round(s.amount_owed, v_decimals),
                               case when v_decimals = 0 then 'FM999999999990' else 'FM999999990.00' end)),
                  upper(coalesce(v_expense.currency, 'USD')))
           || case when round(coalesce((v_old_shares ->> s.user_id::text)::numeric, 0), v_decimals) <> round(s.amount_owed, v_decimals)
                   then format(' (quoted %s %s)',
                               trim(to_char(round(coalesce((v_old_shares ->> s.user_id::text)::numeric, 0), v_decimals),
                                            case when v_decimals = 0 then 'FM999999999990' else 'FM999999990.00' end)),
                               upper(coalesce(v_expense.currency, 'USD')))
                   else '' end,
           v_expense.group_id,
           jsonb_build_object(
             'sender', v_sender_name,
             'sender_id', auth.uid(),
             'expense_id', v_expense.id,
             'group_id', v_expense.group_id,
             'group_name', v_group_name,
             'is_direct', coalesce(v_is_direct, false),
             'description', v_expense.description,
             'amount', round(s.amount_owed, v_decimals)::text,
             'old_amount', round(coalesce((v_old_shares ->> s.user_id::text)::numeric, 0), v_decimals)::text,
             'currency', upper(coalesce(v_expense.currency, 'USD')))
    from jsonb_populate_recordset(null::public.expense_splits, p_splits) s
    where s.user_id <> auth.uid() and s.amount_owed > 0;
  exception when others then
    null;
  end;

  perform public._log_expense_activity('finalized', v_expense, auth.uid(), p_old => v_old, p_splits => p_splits);  -- specs/activity-log.md

  return to_jsonb(v_expense);
end;
$function$;

revoke execute on function public.finalize_expense(bigint, jsonb, jsonb) from public, anon;
grant execute on function public.finalize_expense(bigint, jsonb, jsonb) to authenticated;

-- Leave a group (migrations/20261215120000_leave_group.sql, specs/leave-group.md).
create or replace function public.leave_group(p_group_id uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_group public.groups;
  v_row bigint;
  v_next_owner uuid;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;

  -- Lock the group, then my row, so two leaves (or a leave and an ownership change) serialize.
  select * into v_group from public.groups where id = p_group_id for update;
  if v_group.id is null then
    return 'not_member';
  end if;
  select m.id into v_row from public.group_members m
  where m.group_id = p_group_id and m.user_id = v_me and m.status = 'accepted'
  for update;
  if v_row is null then
    return 'not_member';
  end if;
  if v_group.is_direct then
    return 'direct_group';
  end if;

  -- Rule 2.1: the same open debts the Balances section shows, so only with current members (a
  -- debt with someone the owner removed can't be settled in the app and doesn't block leaving).
  if exists (
    select 1 from public.get_pair_debts(array[p_group_id]) d
    where v_me in (d.debtor_id, d.creditor_id)
      and exists (select 1 from public.group_members m
                  where m.group_id = p_group_id and m.status = 'accepted'
                    and m.user_id = case when d.debtor_id = v_me then d.creditor_id else d.debtor_id end)
  ) then
    return 'balance_not_zero';
  end if;

  -- Rule 2.2: pending expenses aren't in balances yet.
  if exists (
    select 1 from public.expenses e
    where e.group_id = p_group_id and e.is_pending
      and (e.paid_by = v_me
           or exists (select 1 from public.expense_splits sp
                      where sp.expenses_id = e.id and sp.user_id = v_me
                        and coalesce(sp.amount_owed, 0) > 0))
  ) then
    return 'pending_expense';
  end if;

  -- Rule 2.3 / 3.2: the longest-standing other member whose account still exists.
  select m.user_id into v_next_owner
  from public.group_members m
  join auth.users u on u.id = m.user_id
  where m.group_id = p_group_id and m.user_id <> v_me and m.status = 'accepted'
    and u.deleted_at is null
  order by m.id
  limit 1;
  if v_next_owner is null then
    return 'last_member';
  end if;

  -- Rule 3.3: repeating expenses that would charge someone who isn't a member.
  delete from public.recurring_expenses r
  where r.group_id = p_group_id
    and (r.paid_by = v_me
         or exists (select 1 from jsonb_array_elements(r.splits) s
                    where lower(s ->> 'user_id') = v_me::text
                      and coalesce((s ->> 'amount_owed')::numeric, 0) > 0));

  -- Rule 3.4
  delete from public.group_chat_reads where group_id = p_group_id and user_id = v_me;
  delete from public.group_chat_push_queue where group_id = p_group_id and recipient_id = v_me;
  delete from public.notifications where group_id = p_group_id and user_id = v_me;

  -- Rule 3.2
  if v_group.created_by = v_me then
    update public.groups set created_by = v_next_owner where id = p_group_id;
  end if;

  -- Rule 3.1
  delete from public.group_members where id = v_row;
  return 'left';
end;
$function$;

revoke execute on function public.leave_group(uuid) from public, anon;
grant execute on function public.leave_group(uuid) to authenticated;

-- Returns the deleted expense's receipt_path so the client can remove the photo.
create or replace function public.delete_expense(p_expense_id bigint)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_row public.expenses;
  v_receipt text;
begin
  if auth.uid() is null or not public._can_manage_expense(p_expense_id) then
    raise exception 'Only the person who added it, the person who paid, or the group owner can delete this expense';
  end if;

  -- specs/activity-log.md: log before the rows go (the recipient is read from the splits).
  select * into v_row from public.expenses where id = p_expense_id;
  perform public._log_expense_activity('deleted', v_row, auth.uid());

  delete from public.expense_splits where expenses_id = p_expense_id;
  delete from public.expenses where id = p_expense_id returning receipt_path into v_receipt;
  return v_receipt;
end;
$function$;

-- Paths a user may still delete from Storage after delete_group removed their membership
-- (migrations/20261126120000). Not written any more since 20261228100000 (file_purge_queue). No client access; read by _may_delete_receipt for the Storage policy.
create table if not exists public.receipt_deletions (
  path text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists idx_receipt_deletions_user on public.receipt_deletions (user_id);
alter table public.receipt_deletions enable row level security;
revoke all on public.receipt_deletions from anon, authenticated;

create or replace function public._may_delete_receipt(p_path text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select exists (
    select 1 from public.receipt_deletions d
    where d.path = p_path and d.user_id = (select auth.uid()) and d.created_at > now() - interval '1 day'
  );
$$;


revoke execute on function public._may_delete_receipt(text) from public, anon;
grant execute on function public._may_delete_receipt(text) to authenticated;

-- Chat photos whose message or group is gone; the user listed removes the files (20261222130000).
create table if not exists public.chat_photo_deletions (
  path text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists idx_chat_photo_deletions_user on public.chat_photo_deletions (user_id);
alter table public.chat_photo_deletions enable row level security;
create policy "Users read own photo deletions" on public.chat_photo_deletions for select to authenticated
  using (user_id = (select auth.uid()));
create policy "Users clear own photo deletions" on public.chat_photo_deletions for delete to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.chat_photo_deletions from anon, authenticated;
grant select, delete on public.chat_photo_deletions to authenticated;

-- BEFORE DELETE on groups (delete_group, or delete_my_account removing an empty group): the messages
-- cascade, so note their photos for the caller first. Never blocks the delete.
create or replace function public.groups_note_chat_photos()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is not null then
    begin
      insert into public.chat_photo_deletions (path, user_id)
      select m.photo_path, auth.uid() from public.group_messages m
      where m.group_id = old.id and m.photo_path is not null
      on conflict (path) do update set user_id = excluded.user_id;
    exception when others then
      null;
    end;
  end if;
  return old;
end;
$function$;
revoke execute on function public.groups_note_chat_photos() from public, anon, authenticated;

-- Used by the Storage policies, so callable by signed-in users; both answer only for the caller.
create or replace function public._may_remove_chat_photo(p_path text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (select 1 from public.chat_photo_deletions d
                 where d.path = p_path and d.user_id = (select auth.uid()));
$function$;

-- A photo is readable by the group's members while a live message shows it, and by its uploader
-- while they are a member (Storage reads the row back on upload). Storage deletes need the row
-- visible too, hence the last branch.
create or replace function public._may_read_chat_photo(p_path text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (select 1 from public.group_messages m
                 where m.photo_path = p_path and m.deleted_at is null
                   and public._is_group_member(m.group_id, (select auth.uid())))
      or exists (select 1 from public.group_members gm
                 where gm.group_id::text = split_part(p_path, '/', 1)
                   and gm.user_id::text = split_part(p_path, '/', 2)
                   and gm.user_id = (select auth.uid()) and gm.status = 'accepted')
      or public._may_remove_chat_photo(p_path);
$function$;

revoke execute on function public._may_remove_chat_photo(text) from public, anon;
grant execute on function public._may_remove_chat_photo(text) to authenticated;
revoke execute on function public._may_read_chat_photo(text) from public, anon;
grant execute on function public._may_read_chat_photo(text) to authenticated;

-- Recently deleted groups (migrations/20261228100000_deleted_groups.sql, specs/deleted-groups.md).
-- Returns no paths: the photos stay until the group is gone for good (the apps up to Beta 7 remove
-- whatever is returned).
create or replace function public.delete_group(p_group_id uuid)
returns text[]
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group public.groups;
begin
  select * into v_group from public.groups where id = p_group_id for update;
  if auth.uid() is null or v_group.id is null or v_group.created_by is distinct from auth.uid() then
    raise exception 'Only the group owner can delete this group';
  end if;
  if v_group.is_direct then
    raise exception 'This group can''t be deleted';
  end if;
  if v_group.deleted_at is not null then
    return '{}';  -- a second tap, or a retry after a lost answer
  end if;

  update public.groups set deleted_at = now(), deleted_by = auth.uid() where id = p_group_id;
  -- One statement, so a member who accepts or archives at the same moment is moved as they are.
  with moved as (
    delete from public.group_members where group_id = p_group_id returning *
  )
  insert into public.deleted_group_members (id, group_id, user_id, nickname, status, archived_at)
  select m.id, m.group_id, m.user_id, m.nickname, m.status, a.archived_at
  from moved m
  left join public.group_archives a on a.group_id = m.group_id and a.user_id = m.user_id;
  delete from public.group_chat_push_queue where group_id = p_group_id;
  return '{}';
end;
$function$;

create or replace function public._deleted_group_kept_for()
returns interval language sql immutable set search_path to 'public'
as $$ select interval '31 days' $$;
revoke execute on function public._deleted_group_kept_for() from public, anon, authenticated;

-- The groups the caller can still bring back, latest first. days_left counts the started day: 31
-- right after deleting, 1 on the last day.
create or replace function public.get_deleted_groups()
returns table (group_id uuid, name text, deleted_at timestamptz, deleted_by_name text, days_left int)
language sql
stable
security definer
set search_path to 'public'
as $function$
  select g.id, g.name, g.deleted_at, p.full_name,
         ceil(extract(epoch from g.deleted_at + public._deleted_group_kept_for() - now()) / 86400)::int
  from public.deleted_group_members m
  join public.groups g on g.id = m.group_id
  left join public.profiles p on p.id = g.deleted_by
  where m.user_id = auth.uid() and m.status = 'accepted'
    and g.deleted_at > now() - public._deleted_group_kept_for()
  order by g.deleted_at desc, g.id;
$function$;
revoke execute on function public.get_deleted_groups() from public, anon;
grant execute on function public.get_deleted_groups() to authenticated;

-- 'restored' (also when another member was faster), or 'not_found': gone for good, or not mine.
create or replace function public.restore_group(p_group_id uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_group public.groups;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  select * into v_group from public.groups where id = p_group_id for update;
  if v_group.id is not null and v_group.deleted_at is null
     and exists (select 1 from public.group_members m
                 where m.group_id = p_group_id and m.user_id = v_me and m.status = 'accepted') then
    return 'restored';
  end if;
  if v_group.id is null or v_group.deleted_at is null
     or v_group.deleted_at <= now() - public._deleted_group_kept_for()
     or not exists (select 1 from public.deleted_group_members m
                    where m.group_id = p_group_id and m.user_id = v_me and m.status = 'accepted') then
    return 'not_found';
  end if;

  update public.groups set deleted_at = null, deleted_by = null where id = p_group_id;
  insert into public.group_members (id, group_id, user_id, nickname, status)
  select m.id, m.group_id, m.user_id, m.nickname, m.status
  from public.deleted_group_members m where m.group_id = p_group_id
  order by m.id;
  insert into public.group_archives (group_id, user_id, archived_at)
  select m.group_id, m.user_id, m.archived_at
  from public.deleted_group_members m where m.group_id = p_group_id and m.archived_at is not null;
  delete from public.deleted_group_members where group_id = p_group_id;
  return 'restored';
end;
$function$;
revoke execute on function public.restore_group(uuid) from public, anon;
grant execute on function public.restore_group(uuid) to authenticated;

-- Notifications about a deleted group are hidden, and come back with it. Answers only for the caller.
create or replace function public._my_deleted_group_ids()
returns setof uuid language sql stable security definer set search_path to 'public'
as $$
  select group_id from public.deleted_group_members where user_id = auth.uid();
$$;
revoke execute on function public._my_deleted_group_ids() from public, anon;
grant execute on function public._my_deleted_group_ids() to authenticated;

-- Nobody joins or is invited while the group is deleted. The lock is the one the foreign key takes
-- anyway; taking it first makes an insert that races delete_group wait and then see the deletion.
create or replace function public.group_members_not_deleted()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_deleted timestamptz;
begin
  select g.deleted_at into v_deleted from public.groups g where g.id = new.group_id for key share;
  if v_deleted is not null then
    raise exception 'This group was deleted' using errcode = '42501';
  end if;
  return new;
end;
$function$;
revoke execute on function public.group_members_not_deleted() from public, anon, authenticated;

-- Notes every photo of the group, receipts and chat, for purge-files. Never blocks the caller.
create or replace function public._queue_group_files(p_group_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  insert into public.file_purge_queue (bucket_id, path)
  select o.bucket_id, o.name from storage.objects o
  where o.bucket_id in ('receipts', 'chat-photos') and o.name like p_group_id::text || '/%'
  on conflict do nothing;
exception when others then
  raise warning 'files of group % not queued: %', p_group_id, sqlerrm;
end;
$function$;
revoke execute on function public._queue_group_files(uuid) from public, anon, authenticated;

-- Deletes the groups whose 31 days are over; everything else cascades. Returns how many.
create or replace function public.purge_deleted_groups()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group uuid;
  v_count integer := 0;
begin
  for v_group in
    select g.id from public.groups g
    where g.deleted_at <= now() - public._deleted_group_kept_for()
    for update skip locked
  loop
    perform public._queue_group_files(v_group);
    delete from public.groups where id = v_group;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$function$;
revoke execute on function public.purge_deleted_groups() from public, anon, authenticated;

-- Asks the edge function to work through file_purge_queue. Uses the send-push secret; without it, or
-- with an empty queue, nothing is sent (returns null).
create or replace function public.request_file_purge()
returns bigint
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_secret text;
begin
  if not exists (select 1 from public.file_purge_queue) then
    return null;
  end if;
  select s.decrypted_secret into v_secret
  from vault.decrypted_secrets s where s.name = 'push_webhook_secret'
  limit 1;
  if v_secret is null or v_secret = '' then
    return null;
  end if;
  return net.http_post(
    url := 'https://xsdkwyudysilhzvlhfvd.supabase.co/functions/v1/purge-files',
    body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    timeout_milliseconds := 60000
  );
end;
$function$;
revoke execute on function public.request_file_purge() from public, anon, authenticated;

create or replace function public.get_or_create_direct_group(p_friend uuid)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_group uuid;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not exists (
    select 1 from public.friends
    where user_id = v_me and friend_id = p_friend and status = 'accepted'
  ) then
    raise exception 'You can only add direct expenses with friends';
  end if;

  select g.id into v_group
  from public.groups g
  where g.is_direct
    and exists (select 1 from public.group_members m where m.group_id = g.id and m.user_id = v_me)
    and exists (select 1 from public.group_members m where m.group_id = g.id and m.user_id = p_friend)
  limit 1;

  if v_group is null then
    insert into public.groups (name, created_by, is_direct) values ('Direct', v_me, true)
    returning id into v_group;
    insert into public.group_members (group_id, user_id, status)
    values (v_group, v_me, 'accepted'), (v_group, p_friend, 'accepted');
  end if;

  return v_group;
end;
$function$;

create or replace function public.join_group_by_invite(p_code text)
 returns uuid language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_group uuid;
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in to join a group';
  end if;

  select id into v_group from public.groups
  where invite_code = p_code and not is_direct and deleted_at is null;
  if v_group is null then
    raise exception 'This invite link is invalid or has been reset';
  end if;

  update public.group_members set status = 'accepted'
  where group_id = v_group and user_id = auth.uid();

  if not found then
    insert into public.group_members (group_id, user_id, status) values (v_group, auth.uid(), 'accepted');
  end if;

  return v_group;
end;
$function$;

create or replace function public.reset_group_invite(p_group_id uuid)
 returns text language plpgsql set search_path to 'public'
as $function$
declare
  v_code text;
begin
  update public.groups
  set invite_code = substr(md5(gen_random_uuid()::text), 1, 10)
  where id = p_group_id and created_by = auth.uid()
  returning invite_code into v_code;

  if v_code is null then
    raise exception 'Only the group owner can reset the invite link';
  end if;
  return v_code;
end;
$function$;

-- Native push (20261210140000, specs/notifications.md P7-P12). Native sends need the vault secret
-- push_webhook_secret (= edge-function secret PUSH_WEBHOOK_SECRET); Expo tokens still go to exp.host.
create or replace function public.register_push_token(
  p_token text, p_platform text default 'expo', p_apns_env text default null)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_me uuid := auth.uid();
  v_platform text := coalesce(p_platform, 'expo');
  v_token text := btrim(coalesce(p_token, ''));
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if v_platform = 'ios' then
    v_token := lower(v_token);
  end if;
  insert into public.push_tokens (token, user_id, platform, apns_env, updated_at)
  values (v_token, v_me, v_platform, case when v_platform = 'ios' then p_apns_env end, now())
  on conflict (token) do update
    set user_id = excluded.user_id,
        platform = excluded.platform,
        apns_env = excluded.apns_env,
        updated_at = now();
exception
  when check_violation then
    raise exception 'Invalid push token' using errcode = '22023';
end;
$function$;

revoke all on function public.register_push_token(text, text, text) from public, anon;
grant execute on function public.register_push_token(text, text, text) to authenticated;

create or replace function public.unregister_push_token(p_token text)
returns void
language sql
security definer
set search_path to ''
as $function$
  delete from public.push_tokens
  where user_id = auth.uid()
    and token in (btrim(coalesce(p_token, '')), lower(btrim(coalesce(p_token, ''))));
$function$;

revoke all on function public.unregister_push_token(text) from public, anon;
grant execute on function public.unregister_push_token(text) to authenticated;

-- 2. Senders (server-only) ----------------------------------------------------------------------
-- Native: one POST to the edge function. Returns the pg_net request id, or null when nothing was
-- sent (no messages, or the shared secret is not configured).
create or replace function public._push_send_native(p_messages jsonb)
returns bigint
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_secret text;
begin
  if p_messages is null or jsonb_typeof(p_messages) <> 'array' or jsonb_array_length(p_messages) = 0 then
    return null;
  end if;
  select s.decrypted_secret into v_secret
  from vault.decrypted_secrets s where s.name = 'push_webhook_secret'
  limit 1;
  if v_secret is null or v_secret = '' then
    return null;
  end if;
  return net.http_post(
    url := 'https://xsdkwyudysilhzvlhfvd.supabase.co/functions/v1/send-push',
    body := jsonb_build_object('messages', p_messages),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    timeout_milliseconds := 10000
  );
end;
$function$;

revoke all on function public._push_send_native(jsonb) from public, anon, authenticated;

create or replace function public._push_send_expo(p_messages jsonb)
returns bigint
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if p_messages is null or jsonb_typeof(p_messages) <> 'array' or jsonb_array_length(p_messages) = 0 then
    return null;
  end if;
  return net.http_post(
    url := 'https://exp.host/--/api/v2/push/send',
    body := p_messages,
    headers := '{"Content-Type": "application/json", "Accept": "application/json"}'::jsonb
  );
end;
$function$;

revoke all on function public._push_send_expo(jsonb) from public, anon, authenticated;

-- Builds and sends one push to every token of p_user. p_data values must be strings.
create or replace function public._push_to_user(
  p_user uuid, p_title text, p_body text, p_data jsonb, p_thread text)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_expo jsonb;
  v_native jsonb;
begin
  if p_user is null or p_body is null then
    return;
  end if;

  select jsonb_agg(jsonb_build_object(
           'to', t.token, 'title', coalesce(p_title, 'Xpenzes'), 'body', p_body,
           'sound', 'default', 'data', coalesce(p_data, '{}'::jsonb)))
  into v_expo
  from public.push_tokens t
  where t.user_id = p_user and t.platform = 'expo';

  select jsonb_agg(jsonb_build_object(
           'token', t.token, 'platform', t.platform, 'apns_env', t.apns_env,
           'title', coalesce(p_title, 'Xpenzes'), 'body', p_body,
           'data', coalesce(p_data, '{}'::jsonb), 'thread_id', coalesce(p_thread, 'xpenzes')))
  into v_native
  from public.push_tokens t
  where t.user_id = p_user and t.platform in ('ios', 'android');

  perform public._push_send_expo(v_expo);
  perform public._push_send_native(v_native);
end;
$function$;

revoke all on function public._push_to_user(uuid, text, text, jsonb, text) from public, anon, authenticated;

-- 3. Notification push (trigger notifications_send_push keeps calling this) ----------------------
create or replace function public.send_push_for_notification()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_title text;
  v_body text;
  v_locale text;
begin
  select p.locale into v_locale from public.profiles p where p.id = new.user_id;
  select r.title, r.body into v_title, v_body
  from public.render_notification(new.kind, new.params, coalesce(v_locale, 'en')) r;
  if v_body is null then
    select coalesce(full_name, 'Xpenzes') into v_title from public.profiles where id = new.sender_id;
    v_body := new.message;
  end if;

  perform public._push_to_user(
    new.user_id, v_title, v_body,
    jsonb_build_object(
      'type', coalesce(new.type, ''),
      'kind', coalesce(new.kind, ''),
      'notification_id', new.id::text,
      'group_id', coalesce(new.group_id::text, '')),
    coalesce(new.group_id::text, 'xpenzes'));

  return new;
exception when others then
  -- Never block the notification insert because of a push problem
  return new;
end;
$function$;

-- 4. Chat push flush ----------------------------------------------------------------------------
-- Title/body of a queued chat push in p_locale (notifications.md P9). Null body = nothing to send.
create or replace function public._render_chat_push(p_payload jsonb, p_count int, p_locale text,
  out title text, out body text)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_loc text := case when p_locale in ('ja', 'zh-Hans', 'zh-Hant') then p_locale else 'en' end;
  v_ws text := (select string_agg(chr(c), '' order by c)
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
  v_name text;
  v_who text;
  v_group text;
  v_preview text;
  v_direct boolean;
begin
  title := null;
  body := null;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    return;
  end if;
  if jsonb_typeof(p_payload -> 'preview') = 'string' then v_preview := p_payload ->> 'preview'; end if;
  if coalesce(v_preview, '') = '' and p_payload -> 'photo' = 'true'::jsonb then
    v_preview := U&'\+01F4F7 ' || public._l10n('Photo', v_loc);  -- a photo without a caption
  end if;
  if v_preview is null or v_preview = '' then
    return;
  end if;
  if jsonb_typeof(p_payload -> 'sender') = 'string' then v_name := p_payload ->> 'sender'; end if;
  if v_name = 'Deleted user' then
    v_who := public._l10n('Deleted user', v_loc);
  else
    v_who := substring(v_name from '[^' || v_ws || ']+');
    if v_who is null then
      v_who := public._l10n('Someone', v_loc);
    end if;
  end if;
  if jsonb_typeof(p_payload -> 'group_name') = 'string' then v_group := p_payload ->> 'group_name'; end if;
  v_direct := coalesce(p_payload -> 'is_direct' = 'true'::jsonb, false);

  if v_direct then
    title := v_who;
    body := v_preview;
  else
    title := coalesce(nullif(v_group, ''), 'Xpenzes')
             || case when coalesce(p_count, 1) > 1 then ' (' || p_count || ')' else '' end;
    body := v_who || ': ' || v_preview;
  end if;
end;
$function$;

revoke all on function public._render_chat_push(jsonb, int, text) from public, anon, authenticated;

-- Sends and deletes queued chat pushes. Rows updated in the last 10 seconds wait (a burst
-- collapses); rows older than 1 hour are dropped unsent (stale). Returns the number sent.
create or replace function public.flush_group_chat_pushes()
returns int
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  r record;
  v_locale text;
  v_title text;
  v_body text;
  v_sent int := 0;
begin
  for r in
    delete from public.group_chat_push_queue q
    where q.updated_at <= now() - interval '10 seconds'
    returning q.*
  loop
    begin
      continue when r.updated_at < now() - interval '1 hour';
      continue when not public._is_group_member(r.group_id, r.recipient_id);
      continue when exists (select 1 from public.group_chat_reads c
                            where c.group_id = r.group_id and c.user_id = r.recipient_id
                              and (c.muted or c.chat_open_until > now()));
      continue when not exists (select 1 from auth.users u
                                where u.id = r.recipient_id and u.deleted_at is null);

      select p.locale into v_locale from public.profiles p where p.id = r.recipient_id;
      select x.title, x.body into v_title, v_body
      from public._render_chat_push(r.payload, r.message_count, coalesce(v_locale, 'en')) x;
      continue when v_body is null;

      perform public._push_to_user(
        r.recipient_id, v_title, v_body,
        jsonb_build_object('type', 'chat_message', 'kind', 'chat_message', 'notification_id', '',
                           'group_id', r.group_id::text),
        'chat-' || r.group_id::text);
      v_sent := v_sent + 1;
    exception when others then
      null;  -- one bad row never stops the rest
    end;
  end loop;
  return v_sent;
end;
$function$;

revoke all on function public.flush_group_chat_pushes() from public, anon, authenticated;

-- Balances (migrations/20261117140000_get_pair_debts.sql, applied)
create or replace function public._currency_decimals(p_code text)
returns integer language sql immutable set search_path to 'public'
as $$
  select case when upper(coalesce(p_code, 'USD')) in ('JPY', 'TWD') then 0 else 2 end; -- TWD: 20261130120000
$$;

-- "1 unit = X USD" estimates, used only for expenses saved without a rate.
-- Rate guard (migration 20261118120000): CHECK expenses_rate_plausible and
-- recurring_expenses_rate_plausible use this. Null is allowed (fallback rate).
create or replace function public._plausible_rate_to_usd(p_code text, p_rate numeric)
returns boolean language sql immutable set search_path to 'public'
as $$
  select p_rate is null or case upper(coalesce(p_code, 'USD'))
    when 'USD' then p_rate = 1
    when 'JPY' then p_rate between 0.003 and 0.02
    when 'EUR' then p_rate between 0.7 and 1.6
    when 'GBP' then p_rate between 0.9 and 2.0
    when 'TWD' then p_rate between 0.015 and 0.06
    else p_rate > 0
  end;
$$;
alter table public.expenses add constraint expenses_rate_plausible
  check (public._plausible_rate_to_usd(currency, exchange_rate_to_usd));
alter table public.recurring_expenses add constraint recurring_expenses_rate_plausible
  check (public._plausible_rate_to_usd(currency, exchange_rate_to_usd));

create or replace function public._fallback_rate_to_usd(p_code text)
returns numeric language sql immutable set search_path to 'public'
as $$
  select case upper(coalesce(p_code, 'USD'))
    when 'USD' then 1::numeric
    when 'JPY' then 1::numeric / 155
    when 'EUR' then 1.08
    when 'GBP' then 1.25
    when 'TWD' then 0.03125
    else 1::numeric
  end;
$$;

create or replace function public.get_pair_debts(p_group_ids uuid[] default null)
returns table (
  group_id uuid,
  debtor_id uuid,
  creditor_id uuid,
  currency text,
  amount text,
  amount_usd text,
  breakdown jsonb
)
language sql stable security invoker set search_path to 'public'
as $$
  with s as (
    -- Each split as a signed amount between the pair (a < b): positive = a owes b.
    select e.group_id,
           least(sp.user_id, e.paid_by) as a,
           greatest(sp.user_id, e.paid_by) as b,
           case when sp.user_id < e.paid_by then 1 else -1 end * sp.amount_owed as signed,
           upper(coalesce(e.currency, 'USD')) as code,
           case when e.exchange_rate_to_usd > 0 then e.exchange_rate_to_usd
                else public._fallback_rate_to_usd(e.currency) end as rate
    from public.expenses e
    join public.expense_splits sp on sp.expenses_id = e.id
    where sp.user_id is not null
      and e.paid_by is not null
      and sp.user_id <> e.paid_by
      and coalesce(sp.amount_owed, 0) <> 0
      and not e.is_pending                         -- pending expenses count once finalized (20261214120000)
      and e.payers is null
      and (p_group_ids is null or e.group_id = any(p_group_ids))

    union all

    -- Several payers (20261222140000, specs/multiple-payers.md rule 4)
    select e.group_id,
           least(d.debtor_id, d.creditor_id),
           greatest(d.debtor_id, d.creditor_id),
           case when d.debtor_id < d.creditor_id then 1 else -1 end * d.amount,
           upper(coalesce(e.currency, 'USD')),
           case when e.exchange_rate_to_usd > 0 then e.exchange_rate_to_usd
                else public._fallback_rate_to_usd(e.currency) end
    from public.expenses e
    cross join lateral public._multi_payer_debts(e.payers, (
      select jsonb_agg(jsonb_build_object('user_id', sp.user_id, 'amount_owed', sp.amount_owed) order by sp.id)
      from public.expense_splits sp where sp.expenses_id = e.id and sp.user_id is not null)) d
    where e.payers is not null
      and not e.is_pending
      and (p_group_ids is null or e.group_id = any(p_group_ids))
  ),
  per_code as (
    select s.group_id, s.a, s.b, s.code,
           sum(s.signed) as net,
           sum(s.signed * s.rate) as usd,
           abs(sum(s.signed)) >= 0.5 / power(10::numeric, public._currency_decimals(s.code)) as is_open
    from s
    group by s.group_id, s.a, s.b, s.code
  ),
  pairs as (
    select c.group_id, c.a, c.b,
           -- USD value of the currencies still open, at their saved rates. A currency that has
           -- netted to zero adds nothing (legacy added the drift between its expense and
           -- settlement rates).
           coalesce(sum(c.usd) filter (where c.is_open), 0) as usd,
           count(*) filter (where c.is_open) as n_open,
           max(c.code) filter (where c.is_open) as only_code,
           sum(c.net) filter (where c.is_open) as only_net
    from per_code c
    group by c.group_id, c.a, c.b
  )
  -- Exactly one open currency: no conversion
  select p.group_id,
         case when p.only_net > 0 then p.a else p.b end,
         case when p.only_net > 0 then p.b else p.a end,
         p.only_code,
         round(abs(p.only_net), public._currency_decimals(p.only_code))::text,
         abs(p.usd)::text,
         jsonb_build_object(p.only_code, round(abs(p.only_net), public._currency_decimals(p.only_code))::text)
  from pairs p
  where p.n_open = 1

  union all

  -- Mixed currencies: combined in USD
  select p.group_id,
         case when p.usd > 0 then p.a else p.b end,
         case when p.usd > 0 then p.b else p.a end,
         null,
         round(abs(p.usd), 2)::text,
         abs(p.usd)::text,
         (select jsonb_object_agg(
                   c.code,
                   round(case when p.usd > 0 then c.net else -c.net end, public._currency_decimals(c.code))::text)
            from per_code c
           where c.group_id = p.group_id and c.a = p.a and c.b = p.b and c.is_open)
  from pairs p
  where p.n_open > 1 and abs(p.usd) >= 0.005;
$$;


revoke execute on function public.get_pair_debts(uuid[]) from public, anon;
grant execute on function public.get_pair_debts(uuid[]) to authenticated;

-- Settle-up breakdown (migrations/20261127130000_pair_breakdown.sql): the expenses behind a pair debt.
create or replace function public.get_pair_breakdown(p_group_id uuid, p_debtor uuid, p_creditor uuid)
returns table (
  expense_id bigint,
  created_at timestamptz,
  description text,
  category text,
  paid_by uuid,
  currency text,
  amount text,
  since_even boolean
)
language sql stable security invoker set search_path to 'public'
as $$
  with pair_rows as (
    select e.id, e.created_at, e.description, e.category, e.paid_by,
           upper(coalesce(e.currency, 'USD')) as code,
           case when e.paid_by = p_creditor then sp.amount_owed else -sp.amount_owed end as signed
    from public.expenses e
    join public.expense_splits sp on sp.expenses_id = e.id
    where e.group_id = p_group_id
      and not e.is_pending                         -- 20261214120000
      and p_debtor <> p_creditor
      and coalesce(sp.amount_owed, 0) <> 0
      and e.payers is null
      and ((e.paid_by = p_creditor and sp.user_id = p_debtor)
        or (e.paid_by = p_debtor and sp.user_id = p_creditor))

    union all

    -- Several payers (20261222140000): listed as paid by whichever of the two is owed.
    select e.id, e.created_at, e.description, e.category, d.creditor_id,
           upper(coalesce(e.currency, 'USD')),
           case when d.creditor_id = p_creditor then d.amount else -d.amount end
    from public.expenses e
    cross join lateral public._multi_payer_debts(e.payers, (
      select jsonb_agg(jsonb_build_object('user_id', sp.user_id, 'amount_owed', sp.amount_owed) order by sp.id)
      from public.expense_splits sp where sp.expenses_id = e.id and sp.user_id is not null)) d
    where e.group_id = p_group_id
      and e.payers is not null
      and not e.is_pending
      and p_debtor <> p_creditor
      and ((d.debtor_id = p_debtor and d.creditor_id = p_creditor)
        or (d.debtor_id = p_creditor and d.creditor_id = p_debtor))
  ),
  running as (
    select r.*,
           row_number() over w as pos,
           abs(sum(r.signed) over (w rows between unbounded preceding and current row))
             < 0.5 / power(10::numeric, public._currency_decimals(r.code)) as even_after
    from pair_rows r
    window w as (partition by r.code order by r.created_at, r.id)
  ),
  marked as (
    select r.*, coalesce(max(case when r.even_after then r.pos end) over (partition by r.code), 0) as last_even
    from running r
  )
  select m.id, m.created_at, m.description, m.category, m.paid_by, m.code, m.signed::text, m.pos > m.last_even
  from marked m
  order by m.created_at desc, m.id desc;
$$;

revoke execute on function public.get_pair_breakdown(uuid, uuid, uuid) from public, anon;
grant execute on function public.get_pair_breakdown(uuid, uuid, uuid) to authenticated;

-- Reminder limit (migrations/20261117160000_reminder_limit.sql)
create or replace function public._last_reminder_at(p_sender uuid, p_recipient uuid, p_group uuid)
returns timestamptz language sql stable security definer set search_path to 'public'
as $$
  select max(created_at) from public.notifications
  where type = 'reminder' and sender_id = p_sender and user_id = p_recipient
    and group_id is not distinct from p_group;
$$;

create or replace function public.enforce_reminder_limit()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
declare
  v_last timestamptz;
begin
  if new.type <> 'reminder' then
    return new;
  end if;
  v_last := public._last_reminder_at(new.sender_id, new.user_id, new.group_id);
  if v_last is not null and v_last > now() - interval '24 hours' then
    raise exception 'You already sent a reminder in the last 24 hours.'
      using errcode = 'P0001', hint = 'next_allowed_at=' || (v_last + interval '24 hours')::text;
  end if;
  return new;
end;
$$;

-- When may the caller remind p_debtor about p_group_id again? null = now.
create or replace function public.reminder_available_at(p_group_id uuid, p_debtor uuid)
returns timestamptz language plpgsql stable security definer set search_path to 'public'
as $$
declare
  v_last timestamptz;
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  v_last := public._last_reminder_at(auth.uid(), p_debtor, p_group_id);
  if v_last is null or v_last <= now() - interval '24 hours' then
    return null;
  end if;
  return v_last + interval '24 hours';
end;
$$;

-- join_group_by_invite, get_or_create_direct_group, register_push_token, unregister_push_token: EXECUTE for
-- authenticated only (anon revoked in 20261123130000 / 20261210140000).

-- Settlement notification cap (migrations/20261123120000_security_hardening.sql):
-- one per sender -> recipient per 8 hours, in any group. Helpers not executable by clients.
create index idx_notifications_settlements on public.notifications (sender_id, user_id, created_at desc)
  where type = 'settlement';

create or replace function public._last_settlement_notice_at(p_sender uuid, p_recipient uuid)
returns timestamptz language sql stable security definer set search_path to 'public'
as $$
  select max(created_at) from public.notifications
  where type = 'settlement' and sender_id = p_sender and user_id = p_recipient;
$$;

create or replace function public.enforce_settlement_notice_limit()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
declare
  v_last timestamptz;
begin
  if new.type <> 'settlement' then
    return new;
  end if;
  v_last := public._last_settlement_notice_at(new.sender_id, new.user_id);
  if v_last is not null and v_last > now() - interval '8 hours' then
    raise exception 'You already sent this person a payment notification in the last 8 hours.'
      using errcode = 'P0001', hint = 'next_allowed_at=' || (v_last + interval '8 hours')::text;
  end if;
  return new;
end;
$$;

-- Removing someone else (owner removes a member or withdraws an invite) resets the invite code,
-- so the removed person can't rejoin with the link they had. Leaving/declining keeps it.
create or replace function public.rotate_invite_on_member_removal()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
begin
  if old.user_id is distinct from auth.uid() then
    update public.groups
    set invite_code = substr(md5(gen_random_uuid()::text), 1, 10)
    where id = old.group_id and not is_direct and deleted_at is null;
  end if;
  return null;
end;
$$;

-- Taking turns with the extra unit (migrations/20261227120000_extra_unit_turns.sql, specs/add-expense.md rule 18).
create or replace function public._extra_units(p_group_id uuid, p_exclude_expense_id bigint default null)
returns table (user_id uuid, currency text, extra numeric)
language sql stable security definer set search_path to 'public'
as $$
  with shares as (
    select e.id, upper(coalesce(e.currency, 'USD')) as currency, s.user_id,
           s.amount_owed * power(10::numeric, public._currency_decimals(e.currency)) as units
    from public.expenses e
    join public.expense_splits s on s.expenses_id = e.id
    where e.group_id = p_group_id
      and e.id is distinct from p_exclude_expense_id
      and s.amount_owed > 0
      and not public._is_settlement_expense(e.category, e.description)
  ), steps as (
    select *, case when units - lag(units) over (partition by id order by units, user_id) > 1 then 1 else 0 end as step
    from shares
  ), runs as (
    select *, sum(step) over (partition by id order by units, user_id) as run from steps
  ), equal_shares as (
    select *, avg(units) over w as exact, max(units) over w - min(units) over w as spread
    from runs window w as (partition by id, run)
  )
  -- Rounded, so thirds that cancel out are exactly 0 and don't decide who is next.
  select q.user_id, q.currency, round(sum(q.units - q.exact), 6)
  from equal_shares q
  where q.spread = 1
  group by q.user_id, q.currency;
$$;
revoke all on function public._extra_units(uuid, bigint) from public, anon, authenticated;

create or replace function public.get_extra_units(p_group_id uuid, p_exclude_expense_id bigint default null)
returns table (user_id uuid, currency text, extra text)
language sql stable security definer set search_path to 'public'
as $$
  select x.user_id, x.currency, x.extra::text
  from public._extra_units(p_group_id, p_exclude_expense_id) x
  where public._is_group_member(p_group_id, auth.uid());
$$;
revoke all on function public.get_extra_units(uuid, bigint) from public, anon;
grant execute on function public.get_extra_units(uuid, bigint) to authenticated;

-- Members whose shares are one unit apart swap them so the larger ones go to whoever is furthest
-- behind (ties: group member order). Every other share, and the total, stays the same.
create or replace function public._rotate_extra_units(p_group_id uuid, p_currency text, p_splits jsonb)
returns table (user_id uuid, amount_owed numeric)
language sql stable security definer set search_path to 'public'
as $$
  with shares as (
    select (s ->> 'user_id')::uuid as user_id, (s ->> 'amount_owed')::numeric as amount,
           (s ->> 'amount_owed')::numeric * power(10::numeric, public._currency_decimals(p_currency)) as units
    from jsonb_array_elements(p_splits) s
  ), steps as (
    select *, case when units - lag(units) over (order by units, user_id) > 1 then 1 else 0 end as step
    from shares where amount > 0
  ), runs as (
    select *, sum(step) over (order by units, user_id) as run from steps
  ), equal_shares as (
    select *, max(units) over (partition by run) - min(units) over (partition by run) as spread from runs
  ), ranked as (
    select q.user_id, q.amount, q.run,
           row_number() over (partition by q.run order by coalesce(x.extra, 0), m.id nulls last, q.user_id) as turn,
           row_number() over (partition by q.run order by q.amount desc, q.user_id) as size
    from equal_shares q
    left join public._extra_units(p_group_id) x on x.user_id = q.user_id and x.currency = upper(coalesce(p_currency, 'USD'))
    left join public.group_members m on m.group_id = p_group_id and m.user_id = q.user_id
    where q.spread = 1
  )
  select s.user_id, coalesce(new.amount, s.amount)
  from shares s
  left join ranked mine on mine.user_id = s.user_id
  left join ranked new on new.run = mine.run and new.size = mine.turn;
$$;
revoke all on function public._rotate_extra_units(uuid, text, jsonb) from public, anon, authenticated;

-- The same day next month, or that month's last day when it is shorter (31 Jan, 28 Feb, 31 Mar).
create or replace function public._next_month_day(p_from date, p_day integer)
returns date
language sql
immutable
set search_path to 'public'
as $$
  select (date_trunc('month', p_from) + interval '1 month')::date
         + least(p_day, extract(day from date_trunc('month', p_from) + interval '2 months' - interval '1 day')::int) - 1;
$$;
revoke execute on function public._next_month_day(date, integer) from public, anon, authenticated;

create or replace function public.process_recurring_expenses()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_row public.expenses;
  r public.recurring_expenses;
  v_expense_id bigint;
  v_next date;
  v_rate numeric;
  v_created integer := 0;
begin
  for r in
    select x.* from public.recurring_expenses x
    where x.next_run <= current_date
      and not exists (select 1 from public.groups g where g.id = x.group_id and g.deleted_at is not null)
    for update of x skip locked
  loop
    v_rate := case when r.currency = 'USD' then 1 else coalesce(
      (select f.rate_to_usd from public.fx_rates f
       where f.currency = r.currency and f.updated_at > now() - interval '3 days'),
      r.exchange_rate_to_usd) end;

    v_next := r.next_run;
    while v_next <= current_date loop
      insert into public.expenses (group_id, paid_by, created_by, description, amount, currency, exchange_rate_to_usd, category, note)
      values (r.group_id, r.paid_by, r.created_by, r.description, r.amount, r.currency, v_rate, r.category, r.note)
      returning id into v_expense_id;

      insert into public.expense_splits (expenses_id, user_id, amount_owed)
      select v_expense_id, s.user_id, s.amount_owed
      from public._rotate_extra_units(r.group_id, r.currency, r.splits) s;  -- specs/add-expense.md rule 18

      select * into v_row from public.expenses where id = v_expense_id;
      perform public._log_expense_activity('added', v_row, null, p_recurring => true);  -- specs/activity-log.md
      v_created := v_created + 1;
      v_next := case r.frequency when 'weekly' then v_next + 7 else public._next_month_day(v_next, r.anchor_day) end;
    end loop;

    update public.recurring_expenses set next_run = v_next where id = r.id;
  end loop;

  return v_created;
end;
$function$;
revoke execute on function public.process_recurring_expenses() from public, anon, authenticated;  -- cron only

-- specs/recurring-and-export.md rule 2a: a repeating expense stops when someone it charges, or its payer, is
-- removed from the group. leave_group does the same for someone who leaves. Deleting a group moves its
-- members out (specs/deleted-groups.md); its repeating expenses wait for a restore.
create or replace function public.group_members_stop_repeats()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  delete from public.recurring_expenses r
  where r.group_id = old.group_id
    and not exists (select 1 from public.groups g where g.id = old.group_id and g.deleted_at is not null)
    and (r.paid_by = old.user_id
         or exists (select 1 from jsonb_array_elements(r.splits) s
                    where lower(s ->> 'user_id') = old.user_id::text
                      and coalesce((s ->> 'amount_owed')::numeric, 0) > 0));
  return null;
end;
$$;
revoke execute on function public.group_members_stop_repeats() from public, anon, authenticated;

-- Backstop behind the expense RPCs (specs/add-expense.md): amounts are whole minor units of a currency the
-- apps know (no half yen), and a payment never turns into an expense or the other way round.
create or replace function public.expenses_check_money()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_decimals integer := public._currency_decimals(new.currency);
begin
  if tg_op = 'INSERT' or new.currency is distinct from old.currency then
    if upper(coalesce(new.currency, 'USD')) not in ('USD', 'EUR', 'GBP', 'JPY', 'TWD') then
      raise exception 'This currency isn''t supported';
    end if;
  end if;
  if tg_op = 'INSERT' or new.currency is distinct from old.currency or new.amount is distinct from old.amount
     or new.payers is distinct from old.payers then
    if new.amount <> round(new.amount, v_decimals)
       or exists (select 1 from jsonb_array_elements(case when jsonb_typeof(new.payers) = 'array' then new.payers else '[]'::jsonb end) p
                  where (p ->> 'amount_paid')::numeric <> round((p ->> 'amount_paid')::numeric, v_decimals)) then
      raise exception 'The amount has too many decimals for this currency';
    end if;
  end if;
  if tg_op = 'UPDATE' and (coalesce(new.category, '') = 'settlement') <> (coalesce(old.category, '') = 'settlement') then
    raise exception 'A payment can''t be changed into an expense';
  end if;
  return new;
end;
$$;
revoke execute on function public.expenses_check_money() from public, anon, authenticated;

create or replace function public.expense_splits_check_money()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if exists (select 1 from public.expenses e
             where e.id = new.expenses_id
               and new.amount_owed <> round(new.amount_owed, public._currency_decimals(e.currency))) then
    raise exception 'A share has too many decimals for this currency';
  end if;
  return new;
end;
$$;
revoke execute on function public.expense_splits_check_money() from public, anon, authenticated;


create or replace function public.request_fx_rates()
 returns void language plpgsql security definer set search_path to 'public', 'extensions'
as $function$
declare
  v_id bigint;
begin
  select net.http_get(url := 'https://open.er-api.com/v6/latest/USD') into v_id;
  insert into public.fx_rate_requests (request_id) values (v_id);
end;
$function$;
revoke execute on function public.request_fx_rates() from public, anon, authenticated;  -- cron only

create or replace function public.store_fx_rates()
 returns integer language plpgsql security definer set search_path to 'public', 'extensions'
as $function$
declare
  v_body jsonb;
  v_code text;
  v_per_usd numeric;
  v_saved integer := 0;
begin
  select r.content::jsonb into v_body
  from public.fx_rate_requests q
  join net._http_response r on r.id = q.request_id
  where r.status_code = 200
  order by q.requested_at desc
  limit 1;

  if v_body is null or v_body->>'result' <> 'success' then
    return 0;
  end if;

  foreach v_code in array array['USD', 'EUR', 'GBP', 'JPY', 'TWD'] loop
    v_per_usd := nullif(v_body->'rates'->>v_code, '')::numeric;
    if v_per_usd > 0 then
      insert into public.fx_rates (currency, rate_to_usd, updated_at)
      values (v_code, 1 / v_per_usd, now())
      on conflict (currency) do update set rate_to_usd = excluded.rate_to_usd, updated_at = now();
      v_saved := v_saved + 1;
    end if;
  end loop;

  delete from public.fx_rate_requests where requested_at < now() - interval '7 days';
  return v_saved;
end;
$function$;
revoke execute on function public.store_fx_rates() from public, anon, authenticated;  -- cron only

-- Account deletion (20261228120000, specs/account.md rule 6)
-- What someone wrote or uploaded, in every group they are or were in (specs/account.md rule 6).
-- Expenses, splits, settlements and the activity log stay: the others' balances depend on them.
create or replace function public._erase_account_content(p_user uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  -- Files first, while the rows that name them exist. Chat photos sit in the author's folder, sent or
  -- not. Receipts count by uploader.
  insert into public.file_purge_queue (bucket_id, path)
  select o.bucket_id, o.name from storage.objects o
  where (o.bucket_id = 'chat-photos' and split_part(o.name, '/', 2) = p_user::text)
     or (o.bucket_id = 'receipts' and o.owner_id = p_user::text)
  on conflict do nothing;
  update public.expenses e set receipt_path = null
  where e.receipt_path in (
    select o.name from storage.objects o where o.bucket_id = 'receipts' and o.owner_id = p_user::text);

  -- Chat: the same soft delete as delete_group_message, so open chats of every app version show
  -- "Message deleted". Triggers clear mentions, photo columns, reactions and mention notifications.
  delete from public.group_chat_push_queue where payload ->> 'sender_id' = p_user::text;
  update public.group_messages set deleted_at = now() where author_id = p_user and deleted_at is null;
  delete from public.group_message_reactions where user_id = p_user;
  delete from public.group_chat_reads where user_id = p_user;

  delete from public.expense_comments where author_id = p_user;
  delete from public.expense_comment_reactions where user_id = p_user;
  update public.expenses set note = null
  where note is not null and coalesce(created_by, paid_by) = p_user;

  -- Rows in other people's lists carry this person's name.
  delete from public.notifications where sender_id = p_user;
  delete from public.group_archives where user_id = p_user;
  delete from public.chat_photo_deletions where user_id = p_user;
  delete from public.receipt_deletions where user_id = p_user;
end;
$function$;
revoke execute on function public._erase_account_content(uuid) from public, anon, authenticated;

-- Deletes an account and everything in rule 6. Server-only, no confirmation: delete_my_account asks for
-- it, and the owner runs this for a deletion request that came by email (supabase/README.md).
-- 'deleted' (also when it already was), or 'not_found'.
create or replace function public._delete_account(p_user uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_deleted timestamptz;
  v_group uuid;
begin
  select u.deleted_at into v_deleted from auth.users u where u.id = p_user for update;
  if not found then
    return 'not_found';
  end if;
  if v_deleted is not null then
    return 'deleted';
  end if;

  -- 0. What they wrote and uploaded, in every group they were ever in
  perform public._erase_account_content(p_user);

  -- 1. Stop future charges, pushes and social links
  delete from public.push_tokens where user_id = p_user;
  delete from public.recurring_expenses r
  where r.created_by = p_user or r.paid_by = p_user
     or exists (select 1 from jsonb_array_elements(r.splits) s where lower(s ->> 'user_id') = p_user::text);
  delete from public.friends where user_id = p_user or friend_id = p_user;
  delete from public.notifications where user_id = p_user;
  delete from public.group_members where user_id = p_user and coalesce(status, 'pending') <> 'accepted';
  delete from public.deleted_group_members where user_id = p_user and coalesce(status, 'pending') <> 'accepted';

  -- 2. Delete groups where nobody else is left. Deleted accounts stay as "Deleted user"
  --    members, so only count members whose account still exists.
  for v_group in
    with people as (
      select group_id, user_id, status from public.group_members
      union all
      select group_id, user_id, status from public.deleted_group_members)
    select g.id from public.groups g
    where (g.created_by = p_user or exists (
            select 1 from people m where m.group_id = g.id and m.user_id = p_user))
      and not exists (
            select 1 from people m
            join auth.users u on u.id = m.user_id
            where m.group_id = g.id and m.user_id <> p_user and m.status = 'accepted'
              and u.deleted_at is null)
  loop
    perform public._queue_group_files(v_group);
    delete from public.expense_splits
    where expenses_id in (select id from public.expenses where group_id = v_group);
    delete from public.expenses where group_id = v_group;
    delete from public.recurring_expenses where group_id = v_group;
    delete from public.group_members where group_id = v_group;
    delete from public.groups where id = v_group;
  end loop;

  -- 3. Hand remaining owned groups to the longest-standing other member who isn't deleted
  update public.groups g
  set created_by = (
    select m.user_id from (
      select id, group_id, user_id, status from public.group_members
      union all
      select id, group_id, user_id, status from public.deleted_group_members) m
    join auth.users u on u.id = m.user_id
    where m.group_id = g.id and m.user_id <> p_user and m.status = 'accepted'
      and u.deleted_at is null
    order by m.id limit 1)
  where g.created_by = p_user;

  -- 4. Anonymize the profile (shared expenses keep pointing at it as "Deleted user")
  update public.profiles
  set full_name = 'Deleted user', username = null, profile_pic_url = null, locale = null
  where id = p_user;
  update public.group_members set nickname = null where user_id = p_user and nickname is not null;
  update public.deleted_group_members set nickname = null where user_id = p_user and nickname is not null;

  -- 5. Remove the login
  delete from auth.mfa_factors where user_id = p_user;
  delete from auth.identities where user_id = p_user;
  delete from auth.refresh_tokens where user_id = p_user::text;
  delete from auth.sessions where user_id = p_user;
  delete from auth.one_time_tokens where user_id = p_user;  -- these hold the email address
  update auth.users set
    email = 'deleted+' || p_user::text || '@deleted.invalid',
    encrypted_password = '',
    phone = null,
    email_change = '',
    phone_change = '',
    raw_user_meta_data = '{}'::jsonb,
    raw_app_meta_data = '{"provider": "deleted", "providers": []}'::jsonb,
    banned_until = 'infinity',
    deleted_at = now()
  where id = p_user;

  delete from public.account_deletion_attempts where user_id = p_user;
  -- The groups removed in step 2 noted their chat photos for the caller; file_purge_queue has them.
  delete from public.chat_photo_deletions where user_id = p_user;
  begin
    perform public.request_file_purge();
  exception when others then
    raise warning 'file purge not requested: %', sqlerrm;  -- the daily run removes the files
  end;
  return 'deleted';
end;
$function$;
revoke execute on function public._delete_account(uuid) from public, anon, authenticated;

-- No friend requests to a deleted account. Older app versions still offer "+ Friend" for one in a group.
create or replace function public._refuse_deleted_friend()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_deleted timestamptz;
begin
  -- The lock waits for a deletion that is running right now.
  select u.deleted_at into v_deleted from auth.users u where u.id = new.friend_id for key share;
  if v_deleted is not null then
    raise exception 'This account was deleted';
  end if;
  return new;
end;
$function$;
revoke execute on function public._refuse_deleted_friend() from public, anon, authenticated;
create trigger refuse_deleted_friend before insert on public.friends
  for each row execute function public._refuse_deleted_friend();

create or replace function public.delete_my_account(p_confirmation text)
returns text
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_me uuid := auth.uid();
  v_user auth.users;
  v_ok boolean;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;

  select * into v_user from auth.users where id = v_me;
  -- A retry after the answer got lost: the access token outlives the account by up to an hour.
  if v_user.deleted_at is not null then
    return 'deleted';
  end if;

  if (select count(*) from public.account_deletion_attempts
      where user_id = v_me and attempted_at > now() - interval '15 minutes') >= 5 then
    return 'too_many_attempts';
  end if;

  -- The same test as the apps' hasPasswordLogin: an email sign-in method confirms with the password,
  -- a Google- or Apple-only account with its email address (even if a password is stored).
  if coalesce(v_user.encrypted_password, '') <> ''
     and (coalesce(v_user.raw_app_meta_data -> 'providers' ? 'email', false)
          or coalesce(v_user.raw_app_meta_data ->> 'provider' = 'email', false)
          or exists (select 1 from auth.identities i where i.user_id = v_me and i.provider = 'email')) then
    v_ok := v_user.encrypted_password = crypt(coalesce(p_confirmation, ''), v_user.encrypted_password);
  else
    v_ok := lower(trim(coalesce(p_confirmation, ''))) = lower(coalesce(v_user.email, ''));
  end if;

  if not v_ok then
    insert into public.account_deletion_attempts (user_id) values (v_me);
    return 'wrong_confirmation';
  end if;

  return public._delete_account(v_me);
end;
$function$;

-- ───────────────────────────── Expense comments (migration 20261208120000) ─────────────────────────────
-- Trims and validates the body; on insert takes group_id from the expense and requires the caller
-- to be an accepted member; on update keeps the identity columns and sets edited_at when the body changed.
-- (security definer; EXECUTE revoked from public/anon/authenticated)
create or replace function public.expense_comments_before_write()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group uuid;
  -- Trim set (spec rule 2), spelled out so it doesn't depend on the database locale: Unicode
  -- White_Space (TAB LF VT FF CR, space, U+0085, U+00A0, U+1680, U+2000-U+200A, U+2028, U+2029,
  -- U+202F, U+205F, U+3000) plus the invisible U+200B, U+200C, U+200D, U+2060, U+FEFF.
  v_trim text := (select '[' || string_agg(chr(c), '' order by c) || ']'
                  from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                    8197, 8198, 8199, 8200, 8201, 8202, 8203, 8204, 8205, 8232, 8233,
                                    8239, 8287, 8288, 12288, 65279]) c);
begin
  new.body := regexp_replace(coalesce(new.body, ''), '^' || v_trim || '+|' || v_trim || '+$', '', 'g');
  if new.body = '' then
    raise exception 'A comment can''t be empty' using errcode = '23514';
  end if;
  if char_length(new.body) > 1000 then
    raise exception 'Comments can be at most 1000 characters' using errcode = '23514';
  end if;

  if tg_op = 'INSERT' then
    select e.group_id into v_group from public.expenses e where e.id = new.expense_id;
    if v_group is null or not exists (
      select 1 from public.group_members m
      where m.group_id = v_group and m.user_id = auth.uid() and m.status = 'accepted'
    ) then
      raise exception 'You can only comment on expenses in your groups' using errcode = '42501';
    end if;
    new.group_id := v_group;
    new.created_at := now();
    new.edited_at := null;
  else
    new.expense_id := old.expense_id;
    new.group_id := old.group_id;
    new.author_id := old.author_id;
    new.created_at := old.created_at;
    new.edited_at := case when new.body is distinct from old.body then now() else old.edited_at end;
  end if;
  return new;
end;
$function$;

-- Notifies every payer and everyone with a share > 0. Never blocks the comment.
create or replace function public.notify_expense_comment()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_exp public.expenses;
  v_name text;
  v_group_name text;
  v_preview text;
  v_user uuid;
  -- Unicode White_Space (see expense_comments_before_write); zero-width characters are kept so
  -- emoji ZWJ sequences survive.
  v_ws text := (select '[' || string_agg(chr(c), '' order by c) || ']'
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
begin
  begin
    select * into v_exp from public.expenses where id = new.expense_id;
    if not found then
      return null;
    end if;
    select full_name into v_name from public.profiles where id = new.author_id;
    select name into v_group_name from public.groups where id = new.group_id;
    v_preview := regexp_replace(new.body, v_ws || '+', ' ', 'g');
    if char_length(v_preview) > 80 then
      v_preview := left(v_preview, 80) || chr(8230);
    end if;

    for v_user in
      select r.uid from (
        select v_exp.paid_by as uid
        union
        select (p ->> 'user_id')::uuid from jsonb_array_elements(coalesce(v_exp.payers, '[]'::jsonb)) p  -- 20261222140000
        union
        select s.user_id from public.expense_splits s
        where s.expenses_id = new.expense_id and s.amount_owed > 0
      ) r
      where r.uid is not null
        and r.uid <> new.author_id
        and not (r.uid = any(coalesce(new.mentions, '{}')))
        and exists (select 1 from public.group_members m
                    where m.group_id = new.group_id and m.user_id = r.uid and m.status = 'accepted')
        and exists (select 1 from auth.users u where u.id = r.uid and u.deleted_at is null)
    loop
      insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
      values (
        v_user, new.author_id, 'comment', 'comment',
        format('%s commented on "%s": %s', coalesce(v_name, 'Someone'), coalesce(v_exp.description, ''), v_preview),
        new.group_id,
        jsonb_build_object(
          'sender', v_name,
          'sender_id', new.author_id,
          'expense_id', new.expense_id,
          'comment_id', new.id,
          'description', v_exp.description,
          'group_id', new.group_id,
          'group_name', v_group_name,
          'preview', v_preview)
      );
    end loop;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- Deleting a comment removes the notifications it created. Never blocks the delete.
create or replace function public.cleanup_expense_comment_notifications()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  begin
    delete from public.notifications
    where kind in ('comment', 'comment_mention') and group_id = old.group_id
      and params->>'comment_id' = old.id::text;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- ───────────────────────────── Group chat (migration 20261208130000) ─────────────────────────────
-- Trigger functions are security definer with EXECUTE revoked from public/anon/authenticated; the RPCs
-- are security definer, EXECUTE revoked from public/anon and granted to authenticated.
-- BEFORE INSERT OR UPDATE. Insert: requires an accepted member, fills the server columns, rate
-- limits, trims and validates the body. Update: keeps the identity columns, refuses changes to a
-- deleted message, turns a delete request into a soft delete, otherwise trims/validates the body
-- and sets edited_at only when the body changed.
create or replace function public.group_messages_before_write()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  -- Trim set (spec rule 2), spelled out so it doesn't depend on the database locale: Unicode
  -- White_Space (TAB LF VT FF CR, space, U+0085, U+00A0, U+1680, U+2000-U+200A, U+2028, U+2029,
  -- U+202F, U+205F, U+3000) plus the invisible U+200B, U+200C, U+200D, U+2060, U+FEFF.
  v_trim text := (select '[' || string_agg(chr(c), '' order by c) || ']'
                  from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                    8197, 8198, 8199, 8200, 8201, 8202, 8203, 8204, 8205, 8232, 8233,
                                    8239, 8287, 8288, 12288, 65279]) c);
begin
  if tg_op = 'INSERT' then
    if auth.uid() is null or not exists (
      select 1 from public.group_members m
      where m.group_id = new.group_id and m.user_id = auth.uid() and m.status = 'accepted'
    ) then
      raise exception 'You can only post in your groups' using errcode = '42501';
    end if;
    new.author_id := auth.uid();
    new.created_at := now();
    new.edited_at := null;
    new.deleted_at := null;

    -- Rate limit: at most 20 messages per user per rolling 60 seconds across all groups
    -- (soft-deleted ones count). The lock serializes concurrent sends of one author.
    perform pg_advisory_xact_lock(hashtextextended('group_messages_rate:' || new.author_id::text, 0));
    if (select count(*) from public.group_messages m
        where m.author_id = new.author_id and m.created_at > now() - interval '60 seconds') >= 20 then
      raise exception 'You''re sending messages too fast' using errcode = 'GC429';
    end if;

    new.body := regexp_replace(coalesce(new.body, ''), '^' || v_trim || '+|' || v_trim || '+$', '', 'g');
    if new.photo_path is null then
      new.photo_width := null;
      new.photo_height := null;
      if new.body = '' then
        raise exception 'A message can''t be empty' using errcode = '23514';
      end if;
    elsif new.photo_path !~ ('^' || new.group_id::text || '/' || new.author_id::text
        || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$') then
      -- Only a photo the author uploaded to this group's folder: never someone else's file.
      raise exception 'That photo can''t be sent here' using errcode = '23514';
    end if;
    if char_length(new.body) > 2000 then
      raise exception 'Messages can be at most 2000 characters' using errcode = '23514';
    end if;
  else
    if old.deleted_at is not null then
      raise exception 'This message was deleted' using errcode = '23514';
    end if;
    new.id := old.id;
    new.group_id := old.group_id;
    new.author_id := old.author_id;
    new.created_at := old.created_at;
    if new.deleted_at is not null then
      new.deleted_at := now();
      new.body := '';
      new.edited_at := old.edited_at;
      if old.photo_path is not null then
        -- The author's app removes the file (Storage has no SQL delete); nobody can read it from now on.
        insert into public.chat_photo_deletions (path, user_id) values (old.photo_path, old.author_id)
        on conflict (path) do nothing;
      end if;
      new.photo_path := null;
      new.photo_width := null;
      new.photo_height := null;
    else
      new.body := regexp_replace(coalesce(new.body, ''), '^' || v_trim || '+|' || v_trim || '+$', '', 'g');
      -- The photo of a message never changes; its caption may be edited or removed.
      new.photo_path := old.photo_path;
      new.photo_width := old.photo_width;
      new.photo_height := old.photo_height;
      if new.body = '' and new.photo_path is null then
        raise exception 'A message can''t be empty' using errcode = '23514';
      end if;
      if char_length(new.body) > 2000 then
        raise exception 'Messages can be at most 2000 characters' using errcode = '23514';
      end if;
      new.edited_at := case when new.body is distinct from old.body then now() else old.edited_at end;
    end if;
  end if;
  return new;
end;
$function$;

-- Push preview: whitespace runs collapsed, first 80 characters plus an ellipsis (chr(8230)) if cut.
-- (EXECUTE revoked from public/anon/authenticated)
create or replace function public._group_chat_preview(p_body text)
returns text
language sql
immutable
set search_path to 'public'
as $function$
  select case when char_length(c) > 80 then left(c, 80) || chr(8230) else c end
  from (select regexp_replace(coalesce(p_body, ''),
          (select '[' || string_agg(chr(x), '' order by x) || ']+'
           from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                             8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) x),
          ' ', 'g') as c) t;
$function$;

-- AFTER INSERT. Queues one pending push per (recipient, group); a burst collapses into the same
-- row (count + latest preview). Never blocks or fails the message.
create or replace function public.group_messages_queue_push()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_name text;
  v_group_name text;
  v_is_direct boolean;
  v_preview text;
begin
  begin
    select full_name into v_name from public.profiles where id = new.author_id;
    select g.name, g.is_direct into v_group_name, v_is_direct from public.groups g where g.id = new.group_id;
    v_preview := public._group_chat_preview(new.body);

    insert into public.group_chat_push_queue as q
      (recipient_id, group_id, message_count, first_message_id, last_message_id, payload)
    select m.user_id, new.group_id, 1, new.id, new.id,
           jsonb_build_object(
             'kind', 'chat_message',
             'group_id', new.group_id,
             'group_name', v_group_name,
             'is_direct', coalesce(v_is_direct, false),
             'sender', v_name,
             'sender_id', new.author_id,
             'message_id', new.id,
             'preview', v_preview,
             'photo', new.photo_path is not null,
             'count', 1)
    from public.group_members m
    where m.group_id = new.group_id
      and m.status = 'accepted'
      and m.user_id <> new.author_id
      and not (m.user_id = any(coalesce(new.mentions, '{}')))
      and not exists (select 1 from public.group_chat_reads r
                      where r.group_id = m.group_id and r.user_id = m.user_id
                        and (r.muted or r.chat_open_until > now()))
      and exists (select 1 from auth.users u where u.id = m.user_id and u.deleted_at is null)
    on conflict (recipient_id, group_id) do update
      set message_count = q.message_count + 1,
          last_message_id = excluded.last_message_id,
          payload = jsonb_set(excluded.payload, '{count}', to_jsonb(q.message_count + 1)),
          updated_at = now();
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- One page of messages, newest first. p_before_id = the oldest message already shown (keyset on
-- created_at, id); an id from another group returns no rows. p_limit is clamped to 1-100.
create or replace function public.get_group_messages(
  p_group_id uuid, p_before_id bigint default null, p_limit int default 50)
returns table (id bigint, group_id uuid, author_id uuid, author_name text, body text,
               created_at timestamptz, edited_at timestamptz, deleted_at timestamptz,
               mentions uuid[], reactions jsonb,
               photo_path text, photo_width int, photo_height int)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_ref_created timestamptz;
  v_ref_id bigint;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only read your groups'' chats' using errcode = '42501';
  end if;
  if p_before_id is not null then
    select m.created_at, m.id into v_ref_created, v_ref_id
    from public.group_messages m where m.id = p_before_id and m.group_id = p_group_id;
    if not found then
      return;
    end if;
  end if;
  return query
    select m.id, m.group_id, m.author_id, p.full_name, m.body, m.created_at, m.edited_at, m.deleted_at,
           m.mentions,
           coalesce((select jsonb_agg(jsonb_build_object('user_id', r.user_id, 'emoji', r.emoji)
                                      order by r.created_at, r.user_id, r.emoji)
                     from public.group_message_reactions r where r.message_id = m.id), '[]'::jsonb),
           m.photo_path, m.photo_width, m.photo_height
    from public.group_messages m
    left join public.profiles p on p.id = m.author_id
    where m.group_id = p_group_id
      and not exists (select 1 from public.user_blocks b
                      where b.blocker_id = v_me and b.blocked_id = m.author_id)  -- specs/chat-safety.md
      and (p_before_id is null or (m.created_at, m.id) < (v_ref_created, v_ref_id))
    order by m.created_at desc, m.id desc
    limit greatest(1, least(coalesce(p_limit, 50), 100));
end;
$function$;

-- Soft delete: only the author while an accepted member. Idempotent on a deleted message.
create or replace function public.delete_group_message(p_message_id bigint)
returns setof public.group_messages
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_msg public.group_messages;
  v_prev public.group_messages;
  v_q public.group_chat_push_queue;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  select * into v_msg from public.group_messages m where m.id = p_message_id;
  if not found or v_msg.author_id <> v_me or not public._is_group_member(v_msg.group_id, v_me) then
    raise exception 'You can only delete your own messages' using errcode = '42501';
  end if;
  if v_msg.deleted_at is null then
    update public.group_messages set deleted_at = now() where id = p_message_id;
    -- Pending pushes whose preview is this message: drop the ones that announce only it; the
    -- others fall back to the newest earlier message of the burst (someone else's, not deleted),
    -- or are dropped when there is none. Deleted text must never be pushed.
    for v_q in
      select * from public.group_chat_push_queue q
      where q.group_id = v_msg.group_id and q.last_message_id = p_message_id
    loop
      select m.* into v_prev from public.group_messages m
      where m.group_id = v_msg.group_id and m.deleted_at is null
        and m.author_id <> v_q.recipient_id
        and not exists (select 1 from public.user_blocks b
                        where b.blocker_id = v_q.recipient_id and b.blocked_id = m.author_id)  -- specs/chat-safety.md
        and m.id >= v_q.first_message_id and m.id < p_message_id
      order by m.created_at desc, m.id desc
      limit 1;
      if v_q.message_count <= 1 or v_prev.id is null then
        delete from public.group_chat_push_queue q
        where q.recipient_id = v_q.recipient_id and q.group_id = v_q.group_id;
      else
        update public.group_chat_push_queue q
        set message_count = v_q.message_count - 1,
            last_message_id = v_prev.id,
            payload = v_q.payload || jsonb_build_object(
              'sender', (select p.full_name from public.profiles p where p.id = v_prev.author_id),
              'sender_id', v_prev.author_id,
              'message_id', v_prev.id,
              'preview', public._group_chat_preview(v_prev.body),
              'photo', v_prev.photo_path is not null,
              'count', v_q.message_count - 1),
            updated_at = now()
        where q.recipient_id = v_q.recipient_id and q.group_id = v_q.group_id;
      end if;
      v_prev := null;
    end loop;
  end if;
  return query select * from public.group_messages m where m.id = p_message_id;
end;
$function$;

-- One row per group where the caller is an accepted member. unread_count counts other people's
-- non-deleted messages newer than last_read_at (never read = all), capped at 100.
create or replace function public.get_group_chat_unread()
returns table (group_id uuid, unread_count int, muted boolean, last_message_at timestamptz)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  return query
    select gm.group_id,
           u.cnt,
           coalesce(r.muted, false),
           l.last_at
    from public.group_members gm
    left join public.group_chat_reads r on r.group_id = gm.group_id and r.user_id = v_me
    cross join lateral (
      select count(*)::int as cnt from (
        select 1
        from public.group_messages m
        where m.group_id = gm.group_id
          and m.created_at > coalesce(r.last_read_at, '-infinity'::timestamptz)
          and m.author_id <> v_me
          and m.deleted_at is null
          and not exists (select 1 from public.user_blocks b
                          where b.blocker_id = v_me and b.blocked_id = m.author_id)  -- specs/chat-safety.md
        order by m.created_at desc, m.id desc
        limit 100
      ) c
    ) u
    left join lateral (
      select m.created_at as last_at
      from public.group_messages m
      where m.group_id = gm.group_id and m.deleted_at is null
        and not exists (select 1 from public.user_blocks b
                        where b.blocker_id = v_me and b.blocked_id = m.author_id)
      order by m.created_at desc, m.id desc
      limit 1
    ) l on true
    where gm.user_id = v_me and gm.status = 'accepted';
end;
$function$;

-- Marks the chat read now (never moves backwards) and drops the caller's pending push.
create or replace function public.mark_group_chat_read(p_group_id uuid)
returns timestamptz
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_at timestamptz;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only use chats of your groups' using errcode = '42501';
  end if;
  insert into public.group_chat_reads as r (group_id, user_id, last_read_at)
  values (p_group_id, v_me, now())
  on conflict (group_id, user_id) do update
    set last_read_at = greatest(coalesce(r.last_read_at, '-infinity'::timestamptz), excluded.last_read_at),
        updated_at = now()
  returning r.last_read_at into v_at;
  delete from public.group_chat_push_queue q where q.recipient_id = v_me and q.group_id = p_group_id;
  return v_at;
end;
$function$;

create or replace function public.set_group_chat_muted(p_group_id uuid, p_muted boolean)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_muted boolean;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only use chats of your groups' using errcode = '42501';
  end if;
  insert into public.group_chat_reads as r (group_id, user_id, muted)
  values (p_group_id, v_me, coalesce(p_muted, false))
  on conflict (group_id, user_id) do update
    set muted = excluded.muted, updated_at = now()
  returning r.muted into v_muted;
  -- Muting also drops a push that is already queued for this chat.
  if v_muted then
    delete from public.group_chat_push_queue q where q.recipient_id = v_me and q.group_id = p_group_id;
  end if;
  return v_muted;
end;
$function$;

-- The chat counts as open for 60 seconds after the last true; false closes it.
create or replace function public.set_group_chat_open(p_group_id uuid, p_open boolean)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only use chats of your groups' using errcode = '42501';
  end if;
  insert into public.group_chat_reads as r (group_id, user_id, chat_open_until)
  values (p_group_id, v_me, case when coalesce(p_open, false) then now() + interval '60 seconds' end)
  on conflict (group_id, user_id) do update
    set chat_open_until = excluded.chat_open_until, updated_at = now();
end;
$function$;

revoke execute on function public.get_group_messages(uuid, bigint, int) from public, anon;
revoke execute on function public.delete_group_message(bigint) from public, anon;
revoke execute on function public.get_group_chat_unread() from public, anon;
revoke execute on function public.mark_group_chat_read(uuid) from public, anon;
revoke execute on function public.set_group_chat_muted(uuid, boolean) from public, anon;
revoke execute on function public.set_group_chat_open(uuid, boolean) from public, anon;
grant execute on function public.get_group_messages(uuid, bigint, int) to authenticated;
grant execute on function public.delete_group_message(bigint) to authenticated;
grant execute on function public.get_group_chat_unread() to authenticated;
grant execute on function public.mark_group_chat_read(uuid) to authenticated;
grant execute on function public.set_group_chat_muted(uuid, boolean) to authenticated;
grant execute on function public.set_group_chat_open(uuid, boolean) to authenticated;

-- ───────────────────────────── Notification language (migration 20261209120000) ─────────────────────────────
-- Saves the caller's effective app language (clients: after sign-in, on start, on every change).
create or replace function public.set_my_locale(p_locale text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  if p_locale is null or p_locale not in ('en', 'ja', 'zh-Hans', 'zh-Hant') then
    raise exception 'Unsupported language' using errcode = '22023';
  end if;
  update public.profiles set locale = p_locale where id = auth.uid();
end;
$function$;

revoke execute on function public.set_my_locale(text) from public, anon;
grant execute on function public.set_my_locale(text) to authenticated;

-- Text for p_key in p_locale; the key itself (English) when there is no translation.
create or replace function public._l10n(p_key text, p_locale text)
returns text
language sql
stable
security definer
set search_path to 'public'
as $function$
  select coalesce((select s.value from public.notification_strings s where s.key = p_key and s.locale = p_locale), p_key);
$function$;

-- Replaces {1}..{9} with p_args[n] in one left-to-right pass: inserted text is never rescanned,
-- so a description containing "{2}" stays literal. A placeholder without an argument is kept.
create or replace function public._fill_placeholders(p_template text, p_args text[])
returns text
language plpgsql
immutable
set search_path to ''
as $function$
declare
  v_out text := '';
  v_i int := 1;
  v_len int;
  v_n int;
begin
  if p_template is null then
    return null;
  end if;
  v_len := char_length(p_template);
  while v_i <= v_len loop
    if substr(p_template, v_i, 1) = '{' and v_i + 2 <= v_len and substr(p_template, v_i + 2, 1) = '}'
       and substr(p_template, v_i + 1, 1) ~ '^[1-9]$' then
      v_n := substr(p_template, v_i + 1, 1)::int;
      if p_args is not null and v_n <= coalesce(array_length(p_args, 1), 0) and p_args[v_n] is not null then
        v_out := v_out || p_args[v_n];
      else
        v_out := v_out || substr(p_template, v_i, 3);
      end if;
      v_i := v_i + 3;
    else
      v_out := v_out || substr(p_template, v_i, 1);
      v_i := v_i + 1;
    end if;
  end loop;
  return v_out;
end;
$function$;

-- The apps' Money.format: sign, symbol, the currency's fixed decimals, no grouping
-- ("$12.50", "<yen>1200", "NT$350", "<euro>3.00", "<pound>3.00"). Unknown code or an amount that
-- isn't a number: "<amount> <CODE>".
create or replace function public._money_text(p_amount text, p_currency text)
returns text
language plpgsql
immutable
set search_path to ''
as $function$
declare
  v_code text := upper(coalesce(p_currency, ''));
  v_symbol text;
  v_value numeric;
begin
  v_symbol := case v_code
    when 'USD' then '$'
    when 'JPY' then chr(165)
    when 'EUR' then chr(8364)
    when 'GBP' then chr(163)
    when 'TWD' then 'NT$'
  end;
  if v_symbol is null or p_amount is null or p_amount !~ '^-?[0-9]+(\.[0-9]+)?$' then
    return coalesce(p_amount, '') || ' ' || v_code;
  end if;
  v_value := round(p_amount::numeric, case when v_code in ('JPY', 'TWD') then 0 else 2 end);
  return case when v_value < 0 then '-' else '' end || v_symbol || abs(v_value)::text;
end;
$function$;

-- Title and body of a notification in p_locale (en / ja / zh-Hans / zh-Hant; anything else =
-- English), with the same rules as the apps. Both null when it can't render (unknown kind,
-- missing or invalid params): callers then use the row's message.
create or replace function public.render_notification(
  p_kind text, p_params jsonb, p_locale text, out title text, out body text)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_loc text := case when p_locale in ('ja', 'zh-Hans', 'zh-Hant') then p_locale else 'en' end;
  -- Unicode White_Space, as in notify_expense_comment.
  v_ws text := (select string_agg(chr(c), '' order by c)
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
  v_name text;
  v_who text;
  v_desc text;
  v_preview text;
  v_amount text;
  v_currency text;
  v_old_amount text;
  v_group text;
  v_direct boolean;
  v_key text;
  v_args text[];
begin
  title := null;
  body := null;
  if p_kind is null or p_params is null or jsonb_typeof(p_params) is distinct from 'object'
     or p_kind not in ('expense_added', 'expense_pending_added', 'expense_finalized', 'settlement', 'reminder', 'comment',
                    'comment_mention', 'chat_mention')
     or not (p_params ? 'sender') then
    return;
  end if;

  -- {1}: first word of the sender's name; exactly 'Deleted user' -> localized; null/blank -> Someone.
  if jsonb_typeof(p_params -> 'sender') = 'string' then
    v_name := p_params ->> 'sender';
  end if;
  if v_name = 'Deleted user' then
    v_who := public._l10n('Deleted user', v_loc);
  else
    v_who := substring(v_name from '[^' || v_ws || ']+');
    if v_who is null then
      v_who := public._l10n('Someone', v_loc);
    end if;
  end if;

  if jsonb_typeof(p_params -> 'description') = 'string' then v_desc := p_params ->> 'description'; end if;
  if jsonb_typeof(p_params -> 'preview') = 'string' then v_preview := p_params ->> 'preview'; end if;
  if jsonb_typeof(p_params -> 'group_name') = 'string' then v_group := p_params ->> 'group_name'; end if;
  if jsonb_typeof(p_params -> 'amount') = 'string' and (p_params ->> 'amount') ~ '^-?[0-9]+(\.[0-9]+)?$' then
    v_amount := p_params ->> 'amount';
  end if;
  if jsonb_typeof(p_params -> 'currency') = 'string'
     and (p_params ->> 'currency') in ('USD', 'JPY', 'EUR', 'GBP', 'TWD') then
    v_currency := p_params ->> 'currency';
  end if;
  if jsonb_typeof(p_params -> 'old_amount') = 'string' and (p_params ->> 'old_amount') ~ '^-?[0-9]+(\.[0-9]+)?$' then
    v_old_amount := p_params ->> 'old_amount';
  end if;
  v_direct := coalesce(p_params -> 'is_direct' = 'true'::jsonb, false);

  if p_kind = 'expense_added' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('New Expense', v_loc);
    v_key := '{1} added "{2}" ' || chr(8212) || ' your share is {3}';
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency)];
  elsif p_kind = 'expense_pending_added' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('New Expense', v_loc);
    v_key := '{1} added "{2}" (pending) ' || chr(8212) || ' your share will be about {3}';
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency)];
  elsif p_kind = 'expense_finalized' then
    if v_desc is null or v_amount is null or v_currency is null then
      return;
    end if;
    title := public._l10n('Expense Finalized', v_loc);
    -- "(quoted ...)" only when the share changed (same rounding as _money_text).
    if v_old_amount is not null and public._money_text(v_old_amount, v_currency) <> public._money_text(v_amount, v_currency) then
      v_key := '{1} finalized "{2}" ' || chr(8212) || ' your share is {3} (quoted {4})';
    else
      v_key := '{1} finalized "{2}" ' || chr(8212) || ' your share is {3}';
    end if;
    v_args := array[v_who, v_desc, public._money_text(v_amount, v_currency),
                    public._money_text(coalesce(v_old_amount, v_amount), v_currency)];
  elsif p_kind in ('settlement', 'reminder') then
    if v_amount is null or v_currency is null or (not v_direct and v_group is null) then
      return;
    end if;
    if p_kind = 'settlement' then
      title := public._l10n('Payment Received', v_loc);
      v_key := case when v_direct then '{1} posted a settlement payment of {2} with you.'
                    else '{1} posted a settlement payment of {2} with you in {3}.' end;
    else
      title := public._l10n('Payment Reminder', v_loc);
      v_key := case when v_direct then '{1} sent a friendly reminder: you owe {2}.'
                    else '{1} sent a friendly reminder: you owe {2} in {3}.' end;
    end if;
    v_args := array[v_who, public._money_text(v_amount, v_currency), coalesce(v_group, '')];
  elsif p_kind = 'comment_mention' then
    if v_desc is null or v_preview is null then
      return;
    end if;
    title := public._l10n('New Mention', v_loc);
    v_key := '{1} mentioned you on "{2}": {3}';
    v_args := array[v_who, v_desc, v_preview];
  elsif p_kind = 'chat_mention' then
    if v_group is null or v_preview is null then
      return;
    end if;
    title := public._l10n('New Mention', v_loc);
    v_key := '{1} mentioned you in {2}: {3}';
    v_args := array[v_who, v_group, v_preview];
  else -- comment
    if v_desc is null or v_preview is null then
      return;
    end if;
    title := public._l10n('New Comment', v_loc);
    v_key := '{1} commented on "{2}": {3}';
    v_args := array[v_who, v_desc, v_preview];
  end if;

  body := public._fill_placeholders(public._l10n(v_key, v_loc), v_args);
end;
$function$;

revoke execute on function public._l10n(text, text) from public, anon, authenticated;
revoke execute on function public._fill_placeholders(text, text[]) from public, anon, authenticated;
revoke execute on function public._money_text(text, text) from public, anon, authenticated;
revoke execute on function public.render_notification(text, jsonb, text) from public, anon, authenticated;

-- Runs for kind 'settlement' / 'reminder' (clients). Keeps only the inputs (settlement:
-- expense_id; reminder: amount + currency), rebuilds params and the English message from server
-- data, and raises one generic error for any problem so nothing about other groups leaks.
-- Rows with kind null (old app versions) never reach it.
create or replace function public.fill_client_notification_params()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_ok boolean := false;
  v_name text;
  v_group_name text;
  v_direct boolean;
  v_exp public.expenses;
  v_split_count int;
  v_split_user uuid;
  v_currency text;
  v_amount_in text;
  v_amount text;
  v_params jsonb;
  v_message text;
begin
  begin
    if new.kind is distinct from new.type
       or auth.uid() is null or new.sender_id is distinct from auth.uid()
       or new.user_id is null or new.user_id = new.sender_id or new.group_id is null
       or new.params is null or jsonb_typeof(new.params) is distinct from 'object' then
      raise exception 'invalid';
    end if;
    select g.name, coalesce(g.is_direct, false) into v_group_name, v_direct
    from public.groups g where g.id = new.group_id;
    if not found
       or not exists (select 1 from public.group_members m where m.group_id = new.group_id
                      and m.user_id = new.sender_id and m.status = 'accepted')
       or not exists (select 1 from public.group_members m where m.group_id = new.group_id
                      and m.user_id = new.user_id and m.status = 'accepted') then
      raise exception 'invalid';
    end if;
    select p.full_name into v_name from public.profiles p where p.id = new.sender_id;

    if new.kind = 'settlement' then
      -- The settlement expense between the two people in this group (either side records it).
      if jsonb_typeof(new.params -> 'expense_id') is distinct from 'number' then
        raise exception 'invalid';
      end if;
      select * into v_exp from public.expenses e where e.id = (new.params ->> 'expense_id')::bigint;
      if not found or v_exp.category is distinct from 'settlement' or v_exp.group_id is distinct from new.group_id then
        raise exception 'invalid';
      end if;
      select count(*), (array_agg(s.user_id))[1] into v_split_count, v_split_user
      from public.expense_splits s where s.expenses_id = v_exp.id;
      if v_split_count <> 1
         or not ((v_exp.paid_by = new.sender_id and v_split_user = new.user_id)
                 or (v_exp.paid_by = new.user_id and v_split_user = new.sender_id)) then
        raise exception 'invalid';
      end if;
      v_currency := upper(coalesce(v_exp.currency, 'USD'));
      v_amount := round(v_exp.amount, public._currency_decimals(v_currency))::text;
    else
      -- reminder: amount (string or number) and currency from the client, checked and rounded.
      if jsonb_typeof(new.params -> 'currency') is distinct from 'string'
         or coalesce(jsonb_typeof(new.params -> 'amount'), '') not in ('string', 'number') then
        raise exception 'invalid';
      end if;
      v_currency := new.params ->> 'currency';
      v_amount_in := new.params ->> 'amount';
      if v_currency not in ('USD', 'JPY', 'EUR', 'GBP', 'TWD')
         or v_amount_in !~ '^[0-9]{1,12}(\.[0-9]{1,4})?$'
         or round(v_amount_in::numeric, public._currency_decimals(v_currency)) <= 0 then
        raise exception 'invalid';
      end if;
      v_amount := round(v_amount_in::numeric, public._currency_decimals(v_currency))::text;
    end if;

    v_params := jsonb_build_object(
      'sender', v_name,
      'sender_id', new.sender_id,
      'group_id', new.group_id,
      'group_name', v_group_name,
      'is_direct', v_direct,
      'amount', v_amount,
      'currency', v_currency);
    if new.kind = 'settlement' then
      v_params := v_params || jsonb_build_object('expense_id', v_exp.id);
      v_message := format('%s posted a settlement payment of %s %s with you%s.',
                          coalesce(v_name, 'Someone'), v_amount, v_currency,
                          case when v_direct or v_group_name is null then '' else ' in ' || v_group_name end);
    else
      v_message := format('%s sent a friendly reminder: you owe %s %s%s.',
                          coalesce(v_name, 'Someone'), v_amount, v_currency,
                          case when v_direct or v_group_name is null then '' else ' in ' || v_group_name end);
    end if;
    v_ok := true;
  exception when others then
    v_ok := false;
  end;

  if not v_ok then
    raise exception 'Invalid notification' using errcode = '22023';
  end if;
  new.params := v_params;
  -- The insert policy allows at most 500 characters (a long name or group name could exceed it).
  new.message := left(v_message, 500);
  return new;
end;
$function$;

revoke execute on function public.fill_client_notification_params() from public, anon, authenticated;

-- ───────────────────────────── Pay links (migration 20261210120000) ─────────────────────────────

create or replace function public._payment_handle_ok(p_kind text, p_handle text)
returns boolean
language sql
immutable
set search_path to ''
as $function$
  select case p_kind
    when 'venmo' then p_handle ~ '^[A-Za-z0-9_-]{5,30}$'
    when 'cashapp' then p_handle ~ '^[A-Za-z0-9]{1,20}$' and p_handle ~ '[A-Za-z]'
    when 'paypal' then p_handle ~ '^[A-Za-z0-9]{1,20}$'
    else false
  end;
$function$;

revoke all on function public._payment_handle_ok(text, text) from public, anon;
grant execute on function public._payment_handle_ok(text, text) to authenticated;

create or replace function public.payment_methods_before_update()
returns trigger
language plpgsql
set search_path to ''
as $function$
begin
  new.id := old.id;
  new.user_id := old.user_id;
  new.created_at := old.created_at;
  new.updated_at := now();
  return new;
end;
$function$;

revoke all on function public.payment_methods_before_update() from public, anon, authenticated;

create or replace function public._clear_payment_methods_on_delete()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  delete from public.payment_methods where user_id = new.id;
  return new;
end;
$function$;

revoke all on function public._clear_payment_methods_on_delete() from public, anon, authenticated;

create or replace function public.get_payment_methods(target uuid)
returns table (kind text, handle text, sort_order int)
language sql
stable
security definer
set search_path to ''
as $function$
  select pm.kind, pm.handle, pm.sort_order
  from public.payment_methods pm
  where auth.uid() is not null
    and target is not null
    and pm.user_id = target
    and not exists (select 1 from auth.users u where u.id = target and u.deleted_at is not null)
    and (
      target = auth.uid()
      or exists (
        select 1 from public.group_members gm
        where gm.user_id = target and gm.status = 'accepted'
          and public._is_group_member(gm.group_id, auth.uid())
      )
    )
  order by pm.sort_order, pm.kind;
$function$;

revoke all on function public.get_payment_methods(uuid) from public, anon;
grant execute on function public.get_payment_methods(uuid) to authenticated;

-- ───── reactions and mentions (20261215170000) ─────

create or replace function public._normalize_mentions(p_ids uuid[], p_group uuid, p_author uuid)
returns uuid[]
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_out uuid[];
begin
  if p_ids is null or cardinality(p_ids) = 0 then
    return '{}';
  end if;
  if cardinality(p_ids) > 20 then
    raise exception 'You can mention at most 20 people' using errcode = '23514';
  end if;
  if exists (select 1 from public.groups g where g.id = p_group and coalesce(g.is_direct, false)) then
    return '{}';
  end if;
  select coalesce(array_agg(x.id order by x.ord), '{}') into v_out
  from (
    select distinct on (u.id) u.id, u.ord
    from unnest(p_ids) with ordinality as u(id, ord)
    where u.id is not null
      and u.id is distinct from p_author
      and exists (select 1 from public.group_members m
                  where m.group_id = p_group and m.user_id = u.id and m.status = 'accepted')
      and exists (select 1 from auth.users au where au.id = u.id and au.deleted_at is null)
    order by u.id, u.ord
  ) x;
  return v_out;
end;
$function$;

create or replace function public.expense_comments_mentions()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  new.mentions := public._normalize_mentions(new.mentions, new.group_id, new.author_id);
  return new;
end;
$function$;

create or replace function public.group_messages_mentions()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if new.deleted_at is not null then
    new.mentions := '{}';
  else
    new.mentions := public._normalize_mentions(new.mentions, new.group_id, new.author_id);
  end if;
  return new;
end;
$function$;

create or replace function public.notify_expense_comment_mentions()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_added uuid[];
  v_removed uuid[] := '{}';
  v_exp public.expenses;
  v_name text;
  v_group_name text;
  v_preview text;
begin
  begin
    if tg_op = 'INSERT' then
      v_added := coalesce(new.mentions, '{}');
    else
      v_added := array(select unnest(new.mentions) except select unnest(old.mentions));
      v_removed := array(select unnest(old.mentions) except select unnest(new.mentions));
    end if;
    if cardinality(v_removed) > 0 then
      delete from public.notifications n
      where n.kind = 'comment_mention' and n.group_id = new.group_id
        and n.params ->> 'comment_id' = new.id::text and n.user_id = any(v_removed);
    end if;
    if cardinality(v_added) = 0 then
      return null;
    end if;

    select * into v_exp from public.expenses where id = new.expense_id;
    if not found then
      return null;
    end if;
    select full_name into v_name from public.profiles where id = new.author_id;
    select name into v_group_name from public.groups where id = new.group_id;
    v_preview := public._group_chat_preview(new.body);

    insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
    select u.id, new.author_id, 'comment', 'comment_mention',
           format('%s mentioned you on "%s": %s', coalesce(v_name, 'Someone'), coalesce(v_exp.description, ''), v_preview),
           new.group_id,
           jsonb_build_object(
             'sender', v_name,
             'sender_id', new.author_id,
             'expense_id', new.expense_id,
             'comment_id', new.id,
             'description', v_exp.description,
             'group_id', new.group_id,
             'group_name', v_group_name,
             'preview', v_preview)
    from unnest(v_added) as u(id)
    where u.id is distinct from new.author_id;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

create or replace function public.group_messages_after_write()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_added uuid[];
  v_removed uuid[] := '{}';
  v_name text;
  v_group_name text;
  v_preview text;
begin
  if tg_op = 'UPDATE' and new.deleted_at is not null then
    if old.deleted_at is null then
      delete from public.group_message_reactions r where r.message_id = new.id;
      begin
        delete from public.notifications n
        where n.kind = 'chat_mention' and n.group_id = new.group_id
          and n.params ->> 'message_id' = new.id::text;
      exception when others then
        null;
      end;
    end if;
    return null;
  end if;

  begin
    if tg_op = 'INSERT' then
      v_added := coalesce(new.mentions, '{}');
    else
      v_added := array(select unnest(new.mentions) except select unnest(old.mentions));
      v_removed := array(select unnest(old.mentions) except select unnest(new.mentions));
    end if;
    if cardinality(v_removed) > 0 then
      delete from public.notifications n
      where n.kind = 'chat_mention' and n.group_id = new.group_id
        and n.params ->> 'message_id' = new.id::text and n.user_id = any(v_removed);
    end if;
    if cardinality(v_added) = 0 then
      return null;
    end if;

    select full_name into v_name from public.profiles where id = new.author_id;
    select name into v_group_name from public.groups where id = new.group_id;
    v_preview := public._group_chat_preview(new.body);

    insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
    select u.id, new.author_id, 'chat_mention', 'chat_mention',
           format('%s mentioned you in %s: %s', coalesce(v_name, 'Someone'), coalesce(v_group_name, ''), v_preview),
           new.group_id,
           jsonb_build_object(
             'sender', v_name,
             'sender_id', new.author_id,
             'group_id', new.group_id,
             'group_name', v_group_name,
             'message_id', new.id,
             'preview', v_preview)
    from unnest(v_added) as u(id)
    where u.id is distinct from new.author_id
      and not exists (select 1 from public.group_chat_reads r
                      where r.group_id = new.group_id and r.user_id = u.id and r.chat_open_until > now());
  exception when others then
    null;
  end;
  return null;
end;
$function$;

create or replace function public.expense_comment_reactions_before_insert()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group uuid;
begin
  select c.group_id into v_group from public.expense_comments c where c.id = new.comment_id;
  if auth.uid() is null or v_group is null or not exists (
    select 1 from public.group_members m
    where m.group_id = v_group and m.user_id = auth.uid() and m.status = 'accepted'
  ) then
    raise exception 'You can only react in your groups' using errcode = '42501';
  end if;
  new.user_id := auth.uid();
  new.group_id := v_group;
  new.created_at := now();
  return new;
end;
$function$;

create or replace function public.group_message_reactions_before_insert()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_msg public.group_messages;
begin
  select * into v_msg from public.group_messages g where g.id = new.message_id;
  if auth.uid() is null or v_msg.id is null or not exists (
    select 1 from public.group_members m
    where m.group_id = v_msg.group_id and m.user_id = auth.uid() and m.status = 'accepted'
  ) then
    raise exception 'You can only react in your groups' using errcode = '42501';
  end if;
  if v_msg.deleted_at is not null then
    raise exception 'You can''t react to a deleted message' using errcode = '23514';
  end if;
  new.user_id := auth.uid();
  new.group_id := v_msg.group_id;
  new.created_at := now();
  return new;
end;
$function$;

revoke execute on function public._normalize_mentions(uuid[], uuid, uuid) from public, anon, authenticated;
revoke execute on function public.expense_comments_mentions() from public, anon, authenticated;
revoke execute on function public.group_messages_mentions() from public, anon, authenticated;
revoke execute on function public.notify_expense_comment_mentions() from public, anon, authenticated;
revoke execute on function public.group_messages_after_write() from public, anon, authenticated;
revoke execute on function public.expense_comment_reactions_before_insert() from public, anon, authenticated;
revoke execute on function public.group_message_reactions_before_insert() from public, anon, authenticated;

-- ───── chat safety: blocks, reports, word filter, terms (20261228130000, specs/chat-safety.md) ─────

-- ============================ blocks ============================

create table public.user_blocks (
  blocker_id uuid not null references public.profiles(id) on delete cascade,
  blocked_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint user_blocks_not_self check (blocker_id <> blocked_id)
);
create index idx_user_blocks_blocked on public.user_blocks (blocked_id);
alter table public.user_blocks enable row level security;
create policy "Users read own blocks" on public.user_blocks for select to authenticated
  using (blocker_id = (select auth.uid()));
revoke all on public.user_blocks from public, anon, authenticated;
grant select on public.user_blocks to authenticated;

create or replace function public.block_user(p_user uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if p_user is null or p_user = v_me or not exists (select 1 from public.profiles p where p.id = p_user) then
    raise exception 'You can''t block this person' using errcode = '22023';
  end if;
  insert into public.user_blocks (blocker_id, blocked_id) values (v_me, p_user) on conflict do nothing;
  delete from public.friends f
  where (f.user_id = v_me and f.friend_id = p_user) or (f.user_id = p_user and f.friend_id = v_me);
  delete from public.notifications n
  where n.user_id = v_me and n.sender_id = p_user
    and coalesce(n.kind, n.type) in ('comment', 'comment_mention', 'chat_mention', 'reminder');
  -- A queued push shows the newest message of a burst.
  delete from public.group_chat_push_queue q
  where q.recipient_id = v_me and q.payload ->> 'sender_id' = p_user::text;
end;
$function$;

create or replace function public.unblock_user(p_user uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  delete from public.user_blocks b where b.blocker_id = auth.uid() and b.blocked_id = p_user;
end;
$function$;

create or replace function public.get_blocked_users()
returns table (user_id uuid, full_name text, username text)
language sql
stable
security definer
set search_path to 'public'
as $function$
  select p.id, p.full_name, p.username
  from public.user_blocks b join public.profiles p on p.id = b.blocked_id
  where b.blocker_id = auth.uid()
  order by b.created_at desc, p.id;
$function$;

revoke execute on function public.block_user(uuid) from public, anon;
revoke execute on function public.unblock_user(uuid) from public, anon;
revoke execute on function public.get_blocked_users() from public, anon;
grant execute on function public.block_user(uuid) to authenticated;
grant execute on function public.unblock_user(uuid) to authenticated;
grant execute on function public.get_blocked_users() to authenticated;

-- Notifications: rows from a blocked person are dropped without an error, so the sender can't tell.
-- Expense and settlement notifications stay: they are about shared money.
create or replace function public.notifications_drop_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if coalesce(new.kind, new.type) in ('comment', 'comment_mention', 'chat_mention', 'reminder')
     and exists (select 1 from public.user_blocks b
                 where b.blocker_id = new.user_id and b.blocked_id = new.sender_id) then
    return null;
  end if;
  return new;
end;
$function$;

create or replace function public.group_chat_push_queue_drop_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if exists (select 1 from public.user_blocks b
             where b.blocker_id = new.recipient_id and b.blocked_id::text = new.payload ->> 'sender_id') then
    return null;
  end if;
  return new;
end;
$function$;

-- Contact between two people when either blocked the other.
create or replace function public._is_blocked_pair(p_a uuid, p_b uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (select 1 from public.user_blocks b
                 where (b.blocker_id = p_a and b.blocked_id = p_b) or (b.blocker_id = p_b and b.blocked_id = p_a));
$function$;

-- The group is a 1:1 group and its two people have a block between them.
create or replace function public._is_blocked_direct_group(p_group uuid, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (select 1 from public.groups g
                 join public.group_members m on m.group_id = g.id and m.user_id <> p_user
                 where g.id = p_group and g.is_direct and public._is_blocked_pair(p_user, m.user_id));
$function$;

create or replace function public.friends_refuse_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if public._is_blocked_pair(new.user_id, new.friend_id) then
    raise exception 'You can''t add this person' using errcode = 'BL403';
  end if;
  return new;
end;
$function$;

create or replace function public.group_messages_refuse_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is not null and public._is_blocked_direct_group(new.group_id, auth.uid()) then
    raise exception 'You can''t message this person' using errcode = 'BL403';
  end if;
  return new;
end;
$function$;

-- Settling up stays possible.
create or replace function public.expenses_refuse_blocked()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is not null and new.category is distinct from 'settlement'
     and public._is_blocked_direct_group(new.group_id, auth.uid()) then
    raise exception 'You can''t add an expense with this person' using errcode = 'BL403';
  end if;
  return new;
end;
$function$;

-- ============================ word filter ============================

-- Case-insensitive regular expressions, matched against the normalized text (_has_blocked_term). Keep them narrow:
-- slurs, threats and explicit sexual terms, not ordinary swearing. Add rows in the SQL editor.
create table public.blocked_terms (
  pattern text primary key,
  category text not null check (category in ('hate', 'threat', 'sexual')),
  created_at timestamptz not null default now()
);
alter table public.blocked_terms enable row level security;
revoke all on public.blocked_terms from public, anon, authenticated;

-- NFKC (full-width and half-width forms), lower case, invisible characters out, whitespace runs to one space.
create or replace function public._has_blocked_term(p_text text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (
    select 1 from public.blocked_terms t
    where regexp_replace(
            regexp_replace(lower(normalize(coalesce(p_text, ''), NFKC)),
                           '[' || chr(173) || chr(8203) || chr(8204) || chr(8205) || chr(8288) || chr(65279) || ']', '', 'g'),
            '\s+', ' ', 'g') ~ t.pattern);
$function$;

-- Arguments: the text columns to check. An update is checked only for columns it changes, so old rows
-- stay editable.
create or replace function public.refuse_offensive_text()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_new jsonb;
  v_old jsonb := '{}'::jsonb;
  v_col text;
begin
  if auth.uid() is null then
    return new;
  end if;
  v_new := to_jsonb(new);
  if tg_op = 'UPDATE' then
    v_old := to_jsonb(old);
  end if;
  foreach v_col in array tg_argv loop
    if (v_new ->> v_col) is distinct from (v_old ->> v_col) and public._has_blocked_term(v_new ->> v_col) then
      raise exception 'This text can''t be posted because it may be offensive. Please change it.' using errcode = 'OC422';
    end if;
  end loop;
  return new;
end;
$function$;

-- ============================ reports ============================

create table public.content_reports (
  id bigint generated always as identity primary key,
  reporter_id uuid references public.profiles(id) on delete set null,        -- null once the reporter deleted their account
  reported_user_id uuid references public.profiles(id) on delete set null,
  kind text not null check (kind in ('message', 'comment', 'expense', 'person')),
  target_id text not null,                                                   -- no FK: the target may be gone
  group_id uuid,
  reason text not null check (reason in ('spam', 'harassment', 'hate', 'sexual', 'violence', 'other')),
  details text check (char_length(details) between 1 and 1000),
  snapshot jsonb not null,                                                   -- the text, photo path and names when reported
  created_at timestamptz not null default now(),
  status text not null default 'open' check (status in ('open', 'dismissed', 'removed', 'suspended')),
  closed_at timestamptz,
  constraint content_reports_closed check ((status = 'open') = (closed_at is null))
);
create unique index content_reports_open_key
  on public.content_reports (reporter_id, kind, target_id) where status = 'open';
create index idx_content_reports_reporter on public.content_reports (reporter_id, created_at);
create index idx_content_reports_reported on public.content_reports (reported_user_id);
alter table public.content_reports enable row level security;
revoke all on public.content_reports from public, anon, authenticated;

-- Who is told about new reports.
create table public.moderators (
  user_id uuid primary key references public.profiles(id) on delete cascade
);
alter table public.moderators enable row level security;
revoke all on public.moderators from public, anon, authenticated;

create or replace function public.report_content(p_kind text, p_target text, p_reason text, p_details text default null)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_author uuid;
  v_group uuid;
  v_snapshot jsonb;
  v_id bigint;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if p_kind = 'person' then
    select p.id, jsonb_build_object('full_name', p.full_name, 'username', p.username)
    into v_author, v_snapshot
    from public.profiles p where p.id::text = lower(p_target);
  elsif p_kind = 'message' then
    select m.author_id, m.group_id, jsonb_build_object('body', m.body, 'photo_path', m.photo_path, 'created_at', m.created_at)
    into v_author, v_group, v_snapshot
    from public.group_messages m
    where m.id::text = p_target and m.deleted_at is null and public._is_group_member(m.group_id, v_me);
  elsif p_kind = 'comment' then
    select c.author_id, c.group_id, jsonb_build_object('body', c.body, 'expense_id', c.expense_id, 'created_at', c.created_at)
    into v_author, v_group, v_snapshot
    from public.expense_comments c
    where c.id::text = p_target and public._is_group_member(c.group_id, v_me);
  elsif p_kind = 'expense' then
    select coalesce(e.created_by, e.paid_by), e.group_id,
           jsonb_build_object('description', e.description, 'note', e.note, 'receipt_path', e.receipt_path, 'created_at', e.created_at)
    into v_author, v_group, v_snapshot
    from public.expenses e
    where e.id::text = p_target and public._is_group_member(e.group_id, v_me);
  else
    raise exception 'Unknown report' using errcode = '22023';
  end if;
  if v_snapshot is null then
    raise exception 'This is no longer there' using errcode = 'RP404';
  end if;
  if v_author = v_me then
    raise exception 'You can''t report yourself' using errcode = '22023';
  end if;

  -- The lock serializes one person's reports, so the limit holds.
  perform pg_advisory_xact_lock(hashtextextended('content_reports:' || v_me::text, 0));
  if exists (select 1 from public.content_reports r
             where r.reporter_id = v_me and r.kind = p_kind and r.target_id = lower(p_target) and r.status = 'open') then
    return;  -- already reported and still open
  end if;
  if (select count(*) from public.content_reports r
      where r.reporter_id = v_me and r.created_at > now() - interval '24 hours') >= 30 then
    raise exception 'You''ve sent a lot of reports today. Try again tomorrow.' using errcode = 'RP429';
  end if;
  insert into public.content_reports (reporter_id, reported_user_id, kind, target_id, group_id, reason, details, snapshot)
  values (v_me, v_author, p_kind, lower(p_target), v_group, p_reason,
          nullif(left(btrim(coalesce(p_details, '')), 1000), ''),
          v_snapshot || jsonb_build_object('author_name', (select p.full_name from public.profiles p where p.id = v_author)))
  returning id into v_id;

  -- Never blocks the report. The apps show an unknown kind's message as it is.
  begin
    insert into public.notifications (user_id, sender_id, type, kind, message, params)
    select mo.user_id, v_me, 'report', 'content_report',
           format('New report #%s: %s (%s)', v_id, p_kind, p_reason),
           jsonb_build_object('report_id', v_id)
    from public.moderators mo;
  exception when others then
    null;
  end;
end;
$function$;

revoke execute on function public.report_content(text, text, text, text) from public, anon;
grant execute on function public.report_content(text, text, text, text) to authenticated;

-- Server only (SQL editor): 'dismiss', 'remove' (the content; an expense keeps its amount and loses its text and
-- photo; a person loses their name) or 'suspend' (remove, and the person can't sign in any more).
-- Closes every open report about the same thing.
create or replace function public.resolve_report(p_report_id bigint, p_action text)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_r public.content_reports;
begin
  select * into v_r from public.content_reports where id = p_report_id for update;
  if not found then
    raise exception 'No report %', p_report_id;
  end if;
  if p_action is null or p_action not in ('dismiss', 'remove', 'suspend') then
    raise exception 'Use dismiss, remove or suspend';
  end if;
  if p_action = 'suspend' and v_r.reported_user_id is null then
    raise exception 'Report % has no person to suspend', p_report_id;
  end if;

  if p_action in ('remove', 'suspend') then
    if v_r.kind = 'message' then
      update public.group_messages set deleted_at = now() where id = v_r.target_id::bigint and deleted_at is null;
      delete from public.group_chat_push_queue where last_message_id = v_r.target_id::bigint;
    elsif v_r.kind = 'comment' then
      delete from public.expense_comments where id = v_r.target_id::bigint;
    elsif v_r.kind = 'expense' then
      update public.expenses set description = 'Removed', note = null, receipt_path = null where id = v_r.target_id::bigint;
      update public.group_activity set description = 'Removed',
             old_description = case when old_description is null then null else 'Removed' end
      where expense_id = v_r.target_id::bigint;
      delete from public.notifications
      where group_id = v_r.group_id and params ->> 'expense_id' = v_r.target_id;
    end if;
    if v_r.kind = 'person' or p_action = 'suspend' then
      update public.profiles set full_name = 'Removed name', username = null, profile_pic_url = null
      where id = v_r.reported_user_id and full_name is distinct from 'Deleted user';
    end if;
  end if;
  if p_action = 'suspend' then
    update auth.users set banned_until = 'infinity' where id = v_r.reported_user_id;
    delete from auth.refresh_tokens where user_id = v_r.reported_user_id::text;
    delete from auth.sessions where user_id = v_r.reported_user_id;
  end if;

  update public.content_reports
  set status = case p_action when 'dismiss' then 'dismissed' when 'remove' then 'removed' else 'suspended' end,
      closed_at = now()
  where status = 'open' and kind = v_r.kind and target_id = v_r.target_id;
  return format('Report %s: %s', p_report_id, p_action);
end;
$function$;

create or replace function public.purge_content_reports()
returns void
language sql
security definer
set search_path to 'public'
as $function$
  delete from public.content_reports where closed_at < now() - interval '1 year';
$function$;

-- ============================ terms of use ============================

create table public.terms_acceptances (
  user_id uuid not null references public.profiles(id) on delete cascade,
  version int not null check (version between 1 and 1000),
  accepted_at timestamptz not null default now(),
  primary key (user_id, version)
);
alter table public.terms_acceptances enable row level security;
create policy "Users read own terms acceptances" on public.terms_acceptances for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.terms_acceptances from public, anon, authenticated;
grant select on public.terms_acceptances to authenticated;

create or replace function public.accept_terms(p_version int)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is null then
    raise exception 'You need to be signed in';
  end if;
  insert into public.terms_acceptances (user_id, version) values (auth.uid(), p_version) on conflict do nothing;
end;
$function$;
revoke execute on function public.accept_terms(int) from public, anon;
grant execute on function public.accept_terms(int) to authenticated;

-- ============================ account deletion ============================

-- delete_my_account anonymizes the profile, it never deletes it. Reports about this account stay until they
-- are purged: deleting the account must not make a report go away.
create or replace function public._clear_safety_data_on_delete()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  delete from public.user_blocks where blocker_id = new.id or blocked_id = new.id;
  delete from public.terms_acceptances where user_id = new.id;
  delete from public.moderators where user_id = new.id;
  update public.content_reports set reporter_id = null where reporter_id = new.id;
  return new;
end;
$function$;

-- ============================ grants and cron ============================

revoke execute on function public._is_blocked_pair(uuid, uuid) from public, anon, authenticated;
revoke execute on function public._is_blocked_direct_group(uuid, uuid) from public, anon, authenticated;
revoke execute on function public._has_blocked_term(text) from public, anon, authenticated;
revoke execute on function public.notifications_drop_blocked() from public, anon, authenticated;
revoke execute on function public.group_chat_push_queue_drop_blocked() from public, anon, authenticated;
revoke execute on function public.friends_refuse_blocked() from public, anon, authenticated;
revoke execute on function public.group_messages_refuse_blocked() from public, anon, authenticated;
revoke execute on function public.expenses_refuse_blocked() from public, anon, authenticated;
revoke execute on function public.refuse_offensive_text() from public, anon, authenticated;
revoke execute on function public.resolve_report(bigint, text) from public, anon, authenticated;
revoke execute on function public.purge_content_reports() from public, anon, authenticated;
revoke execute on function public._clear_safety_data_on_delete() from public, anon, authenticated;
