-- Tests for migrations/20261228120000_delete_account_content.sql (specs/account.md rule 6).
-- One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh supabase/tests/delete_account_content_test.sql
--
-- Cast: A deletes the account. A and B share "Trip"; A left "Old" (B's); A is alone in "Solo".

begin;

-- The local runner has no pg_cron or vault.
do $$ begin
  if to_regnamespace('cron') is null then
    create schema cron;
    create table cron.job (jobname text primary key, schedule text, command text);
    create function cron.schedule(text, text, text) returns bigint language sql as
      'insert into cron.job values ($1, $2, $3); select 1::bigint';
    create function cron.unschedule(text) returns boolean language sql as
      'delete from cron.job where jobname = $1; select true';
  end if;
  if to_regnamespace('vault') is null then
    create schema vault;
    create table vault.decrypted_secrets (name text, decrypted_secret text);
  end if;
end $$;

-- >>> MIGRATION <<<

create schema da_test;
create table da_test.ids (k text primary key, v uuid);
insert into da_test.ids select k, gen_random_uuid()
  from unnest(array['A', 'B', 'M', 'trip', 'old', 'solo', 'f1', 'f2', 'f3', 'f4', 'f5', 'f6']) k;
create table da_test.vars (k text primary key, v bigint);
create table da_test.seen (k text primary key, v text);
create function da_test.id(p text) returns uuid language sql stable as $$ select v from da_test.ids where k = p $$;
create function da_test.v(p text) returns bigint language sql stable as $$ select v from da_test.vars where k = p $$;
create function da_test.receipt(g text, f text) returns text language sql stable as $$
  select da_test.id(g) || '/' || da_test.id(f) || '.jpg' $$;
create function da_test.photo(g text, u text, f text) returns text language sql stable as $$
  select da_test.id(g) || '/' || da_test.id(u) || '/' || da_test.id(f) || '.jpg' $$;
create function da_test.email(p text) returns text language sql stable as $$
  select lower(p) || '-da-' || substr(da_test.id(p)::text, 1, 8) || '@example.invalid' $$;
create function da_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'DELETE ACCOUNT CONTENT TEST FAILED: %', what; end if; end $$;
create function da_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate || ': ' || sqlerrm; end $$;
create function da_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', da_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', da_test.id(p)::text, true);
  set local role authenticated;
end $$;
create function da_test.say(g text, t text) returns bigint language sql as $$
  insert into public.group_messages (group_id, body) values (da_test.id(g), t) returning id $$;
create function da_test.comment(e text, t text) returns bigint language sql as $$
  insert into public.expense_comments (expense_id, body) values (da_test.v(e), t) returning id $$;
create function da_test.expense(g text, payer text, d text, n text, r text) returns bigint language sql as $$
  select (public.create_expense_with_splits(
    jsonb_strip_nulls(jsonb_build_object('group_id', da_test.id(g), 'paid_by', da_test.id(payer), 'description', d, 'amount', '30.00',
      'currency', 'USD', 'exchange_rate_to_usd', '1', 'category', 'food', 'note', n, 'receipt_path', r)),
    jsonb_build_array(jsonb_build_object('user_id', da_test.id('A'), 'amount_owed', '15.00'),
                      jsonb_build_object('user_id', da_test.id('B'), 'amount_owed', '15.00'))) ->> 'id')::bigint $$;
grant usage on schema da_test to authenticated;
grant select, insert on all tables in schema da_test to authenticated;
grant execute on all functions in schema da_test to authenticated;

insert into auth.users (id, email, email_change) select v, da_test.email(k), 'new-' || da_test.email(k)
  from da_test.ids where k in ('A', 'B', 'M');
insert into auth.one_time_tokens (id, user_id, token_type, token_hash, relates_to)
  select gen_random_uuid(), v, 'recovery_token', v::text, da_test.email(k) from da_test.ids where k in ('A', 'B');
insert into public.profiles (id, full_name, username)
  select v, 'Da' || k || ' Person', 'da_' || lower(k) || '_' || substr(v::text, 1, 6) from da_test.ids where k in ('A', 'B', 'M');
insert into public.groups (id, name, created_by) values
  (da_test.id('trip'), 'Trip', da_test.id('A')), (da_test.id('old'), 'Old', da_test.id('B')), (da_test.id('solo'), 'Solo', da_test.id('A'));
insert into public.group_members (group_id, user_id, status, nickname) values
  (da_test.id('trip'), da_test.id('A'), 'accepted', 'Annie'), (da_test.id('trip'), da_test.id('B'), 'accepted', 'Bee'),
  (da_test.id('old'), da_test.id('A'), 'accepted', null), (da_test.id('old'), da_test.id('B'), 'accepted', null),
  (da_test.id('solo'), da_test.id('A'), 'accepted', null);

-- Files: receipts by A (f1) and B (f2) in Trip; A's chat photo (f3), one A never sent (f4), B's (f5);
-- a receipt in Solo with no known uploader (f6).
insert into storage.objects (bucket_id, name, owner_id) values
  ('receipts', da_test.receipt('trip', 'f1'), da_test.id('A')::text),
  ('receipts', da_test.receipt('trip', 'f2'), da_test.id('B')::text),
  ('chat-photos', da_test.photo('trip', 'A', 'f3'), da_test.id('A')::text),
  ('chat-photos', da_test.photo('trip', 'A', 'f4'), da_test.id('A')::text),
  ('chat-photos', da_test.photo('trip', 'B', 'f5'), da_test.id('B')::text),
  ('receipts', da_test.receipt('solo', 'f6'), null);

select da_test.act('A');
insert into da_test.vars select 'e_a', da_test.expense('trip', 'A', 'Dinner', 'A''s note', da_test.receipt('trip', 'f1'));
insert into da_test.vars select 'c_a', da_test.comment('e_a', 'by A');
insert into da_test.vars select 'm_a', da_test.say('trip', 'A''s secret');
insert into da_test.vars select 'm_old', da_test.say('old', 'before leaving');
insert into public.group_messages (group_id, body, photo_path, photo_width, photo_height)
  values (da_test.id('trip'), 'look', da_test.photo('trip', 'A', 'f3'), 10, 10);
select public.leave_group(da_test.id('old'));
select da_test.act('B');
insert into da_test.vars select 'e_b', da_test.expense('trip', 'B', 'Taxi', 'B''s note', da_test.receipt('trip', 'f2'));
insert into da_test.vars select 'c_b', da_test.comment('e_a', 'by B');
insert into da_test.vars select 'm_b', da_test.say('trip', 'B''s text');
insert into public.group_messages (group_id, body, photo_path, photo_width, photo_height)
  values (da_test.id('trip'), '', da_test.photo('trip', 'B', 'f5'), 10, 10);
insert into public.group_message_reactions (message_id, emoji) values (da_test.v('m_a'), U&'\+01F44D');
select da_test.act('A');
insert into public.group_message_reactions (message_id, emoji) values (da_test.v('m_b'), U&'\+01F44D');
insert into public.expense_comment_reactions (comment_id, emoji) values (da_test.v('c_b'), U&'\+01F44D');
reset role;
select da_test.check(not exists (select 1 from public.group_members where group_id = da_test.id('old') and user_id = da_test.id('A')), 'A left Old');
select da_test.check(exists (select 1 from public.notifications where user_id = da_test.id('B') and sender_id = da_test.id('A')), 'B has notifications from A');
select da_test.check(exists (select 1 from public.group_chat_push_queue where payload ->> 'sender_id' = da_test.id('A')::text), 'a push with A''s words waits');
select da_test.act('B');
insert into da_test.seen select 'debts', coalesce(jsonb_agg(to_jsonb(d) order by d::text), '[]')::text from public.get_pair_debts(null) d;
insert into da_test.seen select 'activity', count(*)::text from public.group_activity where group_id = da_test.id('trip');

-- Nobody can reach the server-only parts.
select da_test.check(da_test.fails(format('select public._delete_account(%L)', da_test.id('A'))) like '42501%', '_delete_account is server-only');
select da_test.check(da_test.fails(format('select public._erase_account_content(%L)', da_test.id('A'))) like '42501%', '_erase_account_content is server-only');

-- A wrong confirmation removes nothing.
select da_test.act('A');
select da_test.check(public.delete_my_account('nope') = 'wrong_confirmation', 'wrong confirmation');
reset role;
select da_test.check((select body from public.group_messages where id = da_test.v('m_a')) = 'A''s secret', 'nothing deleted yet');

select da_test.act('A');
select da_test.check(public.delete_my_account(da_test.email('A')) = 'deleted', 'A deletes the account');
select da_test.check(public.delete_my_account(da_test.email('A')) = 'deleted', 'a retry with the old token says deleted again');
reset role;

-- Gone
select da_test.check(not exists (select 1 from public.group_messages where author_id = da_test.id('A')
  and (deleted_at is null or body <> '' or photo_path is not null or mentions <> '{}')), 'all messages deleted, also in a group A left');
select da_test.check(exists (select 1 from public.group_messages where id = da_test.v('m_old')), 'as "Message deleted", not missing');
select da_test.check(not exists (select 1 from public.expense_comments where author_id = da_test.id('A')), 'comments');
select da_test.check(not exists (select 1 from public.group_message_reactions where user_id = da_test.id('A'))
  and not exists (select 1 from public.expense_comment_reactions where user_id = da_test.id('A')), 'reactions');
select da_test.check(not exists (select 1 from public.notifications where da_test.id('A') in (user_id, sender_id)), 'notifications to and from A');
select da_test.check(not exists (select 1 from public.group_chat_push_queue where payload ->> 'sender_id' = da_test.id('A')::text), 'waiting pushes');
select da_test.check(not exists (select 1 from public.group_chat_reads where user_id = da_test.id('A')), 'read state');
select da_test.check((select note is null and receipt_path is null from public.expenses where id = da_test.v('e_a')), 'note and receipt of A''s expense');
select da_test.check(not exists (select 1 from public.group_members where user_id = da_test.id('A') and nickname is not null), 'nickname');
select da_test.check(not exists (select 1 from auth.users where id = da_test.id('A') and (email || coalesce(email_change, '')) like '%example.invalid%')
  and not exists (select 1 from auth.one_time_tokens where user_id = da_test.id('A')), 'email addresses');
select da_test.check(not exists (select 1 from public.groups where id = da_test.id('solo')), 'the group with nobody else left');
select da_test.check((select array_agg(path order by path) from public.file_purge_queue)
  = (select array_agg(p order by p) from unnest(array[da_test.receipt('trip', 'f1'), da_test.photo('trip', 'A', 'f3'),
       da_test.photo('trip', 'A', 'f4'), da_test.receipt('solo', 'f6')]) p), 'exactly A''s files and Solo''s are queued');
select da_test.check(not exists (select 1 from public.chat_photo_deletions where user_id = da_test.id('A')), 'no photo notes left for A');

-- Kept
select da_test.check((select full_name = 'Deleted user' and username is null from public.profiles where id = da_test.id('A')), 'anonymized profile');
select da_test.check((select created_by from public.groups where id = da_test.id('trip')) = da_test.id('B'), 'Trip has a new owner');
select da_test.check((select description = 'Dinner' and amount = 30 and paid_by = da_test.id('A') from public.expenses where id = da_test.v('e_a')), 'the shared expense');
select da_test.check((select note = 'B''s note' and receipt_path = da_test.receipt('trip', 'f2') from public.expenses where id = da_test.v('e_b')), 'B''s note and receipt');
select da_test.check((select body from public.group_messages where id = da_test.v('m_b')) = 'B''s text'
  and (select body from public.expense_comments where id = da_test.v('c_b')) = 'by B', 'B''s message and comment');
select da_test.check((select nickname from public.group_members where group_id = da_test.id('trip') and user_id = da_test.id('B')) = 'Bee', 'B''s nickname');
select da_test.check((select relates_to from auth.one_time_tokens where user_id = da_test.id('B')) = da_test.email('B'), 'B''s login');
select da_test.act('B');
select da_test.check((select coalesce(jsonb_agg(to_jsonb(d) order by d::text), '[]')::text from public.get_pair_debts(null) d)
  = (select v from da_test.seen where k = 'debts'), 'B''s balances are unchanged');
select da_test.check((select count(*)::text from public.group_activity where group_id = da_test.id('trip'))
  = (select v from da_test.seen where k = 'activity'), 'the activity log');
select da_test.check((select count(*) from public.get_group_messages(da_test.id('trip'), null, 100)) = 4, 'the chat still loads');
select da_test.check(da_test.fails(format('insert into public.friends (user_id, friend_id, status) values (%L, %L, ''pending'')',
  da_test.id('B'), da_test.id('A'))) like '%This account was deleted', 'no friend request to a deleted account');
select da_test.check(da_test.fails(format('insert into public.friends (user_id, friend_id, status) values (%L, %L, ''pending'')',
  da_test.id('B'), da_test.id('M'))) is null, 'a friend request to anyone else');
reset role;

-- A request by email: the owner runs it from the dashboard, signed in as nobody.
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
select da_test.check(public._delete_account(gen_random_uuid()) = 'not_found', 'unknown account');
select da_test.check((select public._delete_account(id) from auth.users where email = da_test.email('M')) = 'deleted', 'by the owner');
select da_test.check((select full_name from public.profiles where id = da_test.id('M')) = 'Deleted user', 'M is anonymized');

-- Rule 4 (20270101120000): what confirms is what the apps ask for.
insert into da_test.ids select k, gen_random_uuid() from unnest(array['G', 'P', 'L', 'I']) k;
insert into auth.users (id, email, encrypted_password, raw_app_meta_data)
  select i.v, da_test.email(i.k), extensions.crypt('secret-pass', extensions.gen_salt('bf', 4)), x.meta
  from da_test.ids i join (values
    ('G', '{"provider": "google", "providers": ["google"]}'::jsonb),  -- a password, but no email sign-in
    ('P', '{"provider": "google", "providers": ["google", "email"]}'),
    ('L', '{"provider": "email"}'),                                   -- no providers list
    ('I', '{"provider": "google", "providers": ["google"]}')) x (k, meta) using (k);
insert into auth.identities (user_id, provider) select v, 'google' from da_test.ids where k in ('G', 'P', 'I');
insert into auth.identities (user_id, provider) select v, 'email' from da_test.ids where k = 'I';
insert into public.profiles (id, full_name, username)
  select v, 'Da' || k || ' Person', 'da_' || lower(k) || '_' || substr(v::text, 1, 6) from da_test.ids where k in ('G', 'P', 'L', 'I');
select da_test.act('G');
select da_test.check(public.delete_my_account('someone@else.invalid') = 'wrong_confirmation', 'Google with a password: a wrong email');
select da_test.check(public.delete_my_account(upper(da_test.email('G'))) = 'deleted', 'Google with a password confirms with the email');
reset role;
select da_test.act('P');
select da_test.check(public.delete_my_account(da_test.email('P')) = 'wrong_confirmation', 'email sign-in: the address is not enough');
select da_test.check(public.delete_my_account('secret-pass') = 'deleted', 'email sign-in confirms with the password');
reset role;
select da_test.act('L');
select da_test.check(public.delete_my_account(da_test.email('L')) = 'wrong_confirmation', 'provider alone counts too');
select da_test.check(public.delete_my_account('secret-pass') = 'deleted', 'and takes the password');
reset role;
select da_test.act('I');
select da_test.check(public.delete_my_account(da_test.email('I')) = 'wrong_confirmation', 'an email identity counts too');
select da_test.check(public.delete_my_account('secret-pass') = 'deleted', 'and takes the password');
reset role;

select 'ALL DELETE ACCOUNT CONTENT TESTS PASSED' as result;
rollback;
