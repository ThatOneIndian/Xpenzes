-- Tests for migrations/20261210140000_native-push.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261210140000_native-push.sql' \
--     supabase/tests/native_push_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- pg_net only sends committed requests, so the queued rows in net.http_request_queue are inspected
-- here and thrown away by the ROLLBACK. The vault secret used below is a throwaway test value.

begin;

-- >>> MIGRATION <<<

create schema np_test;
create table np_test.ids (k text primary key, v uuid);
insert into np_test.ids
  select k, gen_random_uuid() from unnest(array['A', 'B', 'C', 'M', 'N', 'g_main', 'g_direct', 'g_other']) k;
create function np_test.id(p text) returns uuid language sql stable as $$ select v from np_test.ids where k = p $$;
create function np_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'NATIVE PUSH TEST FAILED: %', what; end if; end $$;
create function np_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate || ': ' || sqlerrm; end $$;
create function np_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
create function np_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', np_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', np_test.id(p)::text, true);
  set local role authenticated;
end $$;
create function np_test.act_none() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  set local role authenticated;
end $$;
grant usage on schema np_test to authenticated, anon;
grant select on all tables in schema np_test to authenticated, anon;
grant execute on all functions in schema np_test to authenticated, anon;

-- Requests queued for pg_net since the test started.
create table np_test.mark as select coalesce(max(id), 0) as id from net.http_request_queue;
create function np_test.reqs(p_url_part text) returns setof jsonb language sql stable as $$
  select jsonb_build_object('url', q.url, 'headers', q.headers, 'body', convert_from(q.body, 'UTF8')::jsonb)
  from net.http_request_queue q
  where q.id > (select id from np_test.mark) and q.url like '%' || p_url_part || '%'
  order by q.id $$;
create function np_test.reset_mark() returns void language sql as $$
  update np_test.mark set id = (select coalesce(max(id), 0) from net.http_request_queue) $$;

insert into auth.users (id, email)
  select v, lower(k) || '-np-' || substr(v::text, 1, 8) || '@example.invalid' from np_test.ids where k not like 'g\_%';
insert into public.profiles (id, full_name, username, locale)
  select v, case k when 'B' then 'Bob Builder' when 'M' then 'Mia Muted' else 'Np ' || k end,
         'np_' || lower(k) || '_' || substr(v::text, 1, 6),
         case k when 'A' then 'ja' else null end
  from np_test.ids where k not like 'g\_%';
insert into public.groups (id, name, created_by, is_direct) values
  (np_test.id('g_main'), 'NP Main', np_test.id('A'), false),
  (np_test.id('g_direct'), 'Direct', np_test.id('A'), true),
  (np_test.id('g_other'), 'NP Other', np_test.id('C'), false);
insert into public.group_members (group_id, user_id, status) values
  (np_test.id('g_main'), np_test.id('A'), 'accepted'),
  (np_test.id('g_main'), np_test.id('B'), 'accepted'),
  (np_test.id('g_main'), np_test.id('M'), 'accepted'),
  (np_test.id('g_main'), np_test.id('N'), 'pending'),
  (np_test.id('g_direct'), np_test.id('A'), 'accepted'),
  (np_test.id('g_direct'), np_test.id('B'), 'accepted'),
  (np_test.id('g_other'), np_test.id('C'), 'accepted');

-- ---- 1. register_push_token / unregister_push_token / RLS -----------------------------------
select np_test.act('A');
select public.register_push_token(repeat('AB', 32), 'ios', 'sandbox');
select np_test.check((select platform || '/' || apns_env || '/' || token from public.push_tokens where user_id = np_test.id('A') and platform = 'ios')
                     = 'ios/sandbox/' || repeat('ab', 32), 'ios token saved lowercase with sandbox');
select public.register_push_token('fcmTOKEN_abc:123-' || repeat('x', 40), 'android', 'production');
select np_test.check((select apns_env from public.push_tokens where platform = 'android' and user_id = np_test.id('A')) is null,
                     'android token ignores apns_env');
select public.register_push_token('ExponentPushToken[abc123]');
select np_test.check((select platform from public.push_tokens where token = 'ExponentPushToken[abc123]') = 'expo',
                     'one-argument call still registers an expo token');
select np_test.check(np_test.fails($q$select public.register_push_token('zz', 'ios', 'sandbox')$q$) like '22023:%Invalid push token%',
                     'bad ios token rejected');
select np_test.check(np_test.fails($q$select public.register_push_token(repeat('a', 64), 'ios', null)$q$) like '22023:%',
                     'ios token without environment rejected');
select np_test.check(np_test.fails($q$select public.register_push_token(repeat('a', 64), 'ios', 'staging')$q$) like '22023:%',
                     'unknown apns environment rejected');
select np_test.check(np_test.fails($q$select public.register_push_token('has space ' || repeat('x', 30), 'android', null)$q$) like '22023:%',
                     'bad android token rejected');
select np_test.check(np_test.fails($q$select public.register_push_token(repeat('a', 64), 'windows', null)$q$) like '22023:%',
                     'unknown platform rejected');
select np_test.check(np_test.fails($q$insert into public.push_tokens (token, user_id, platform) values ('bad', auth.uid(), 'ios')$q$) is not null,
                     'direct insert of a bad token also rejected');
select np_test.check((select count(*) from public.push_tokens) = 3, 'A sees exactly its 3 tokens');
reset role;

select np_test.act('B');
select np_test.check((select count(*) from public.push_tokens) = 0, 'B cannot see A tokens (RLS)');
select np_test.check(np_test.rows($q$delete from public.push_tokens$q$) = 0, 'B cannot delete A tokens directly');
select public.unregister_push_token(repeat('ab', 32));
reset role;
select np_test.check((select count(*) from public.push_tokens where user_id = np_test.id('A')) = 3,
                     'B unregistering A token removes nothing');

select np_test.act('B');
select public.register_push_token('ExponentPushToken[abc123]');
reset role;
select np_test.check((select user_id from public.push_tokens where token = 'ExponentPushToken[abc123]') = np_test.id('B'),
                     'registering an existing token moves it to the caller');
select np_test.act('B');
select public.unregister_push_token('ExponentPushToken[abc123]');
select public.unregister_push_token('ExponentPushToken[not-there]');
reset role;
select np_test.check(not exists (select 1 from public.push_tokens where token = 'ExponentPushToken[abc123]'),
                     'own unregister deletes; unknown token is a no-op');

select np_test.act('A');
select public.unregister_push_token(upper(repeat('ab', 32)));
reset role;
select np_test.check(not exists (select 1 from public.push_tokens where platform = 'ios' and user_id = np_test.id('A')),
                     'ios unregister is case-insensitive');

select np_test.act_none();
select np_test.check(np_test.fails($q$select public.register_push_token(repeat('a', 64), 'ios', 'sandbox')$q$) like '%signed in%',
                     'register needs a session');
reset role;

select np_test.check(not has_function_privilege('anon', 'public.register_push_token(text,text,text)', 'execute'), 'anon cannot register');
select np_test.check(not has_function_privilege('anon', 'public.unregister_push_token(text)', 'execute'), 'anon cannot unregister');
select np_test.check(not has_function_privilege('authenticated', 'public._push_send_native(jsonb)', 'execute'), 'clients cannot call _push_send_native');
select np_test.check(not has_function_privilege('authenticated', 'public._push_send_expo(jsonb)', 'execute'), 'clients cannot call _push_send_expo');
select np_test.check(not has_function_privilege('authenticated', 'public._push_to_user(uuid,text,text,jsonb,text)', 'execute'), 'clients cannot call _push_to_user');
select np_test.check(not has_function_privilege('authenticated', 'public.flush_group_chat_pushes()', 'execute'), 'clients cannot flush');
select np_test.check(not has_function_privilege('authenticated', 'public._render_chat_push(jsonb,int,text)', 'execute'), 'clients cannot render chat pushes');

-- ---- 2. Notification push --------------------------------------------------------------------
-- A: one ios + one android + one expo token.
select np_test.act('A');
select public.register_push_token(repeat('cd', 32), 'ios', 'production');
select public.register_push_token('ExponentPushToken[aaa]');
reset role;

-- 2a. Without the shared secret: Expo still goes out, nothing native.
delete from vault.secrets where name = 'push_webhook_secret';
select np_test.reset_mark();
insert into public.notifications (user_id, sender_id, type, message, group_id)
values (np_test.id('A'), np_test.id('B'), 'expense', 'Bob added "Tea" - your share is 3.00 USD', np_test.id('g_main'));
select np_test.check((select count(*) from np_test.reqs('exp.host')) = 1, 'expo push queued');
select np_test.check((select count(*) from np_test.reqs('send-push')) = 0, 'no native push without the secret');
select np_test.check((select r -> 'body' -> 0 ->> 'to' from np_test.reqs('exp.host') r) = 'ExponentPushToken[aaa]', 'expo body targets the expo token');

-- 2b. With the secret: one POST to send-push carrying both native tokens.
select vault.create_secret('np-test-secret-value', 'push_webhook_secret');
select np_test.reset_mark();
insert into public.notifications (user_id, sender_id, type, message, group_id)
values (np_test.id('A'), np_test.id('B'), 'expense', 'Bob added "Tea" - your share is 3.00 USD', np_test.id('g_main'));
select np_test.check((select count(*) from np_test.reqs('send-push')) = 1, 'one send-push request');
select np_test.check((select r -> 'headers' ->> 'x-push-secret' from np_test.reqs('send-push') r) = 'np-test-secret-value', 'secret header sent');
select np_test.check((select r ->> 'url' from np_test.reqs('send-push') r) = 'https://xsdkwyudysilhzvlhfvd.supabase.co/functions/v1/send-push', 'send-push url');
select np_test.check((select jsonb_array_length(r -> 'body' -> 'messages') from np_test.reqs('send-push') r) = 2, 'ios + android messages');
select np_test.check((select string_agg(m ->> 'platform' || ':' || coalesce(m ->> 'apns_env', '-'), ',' order by m ->> 'platform')
                      from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m) = 'android:-,ios:production',
                     'platform and environment per message');
select np_test.check((select m ->> 'body' from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m limit 1)
                     = 'Bob added "Tea" - your share is 3.00 USD', 'kind-null row pushes its message');
select np_test.check((select m ->> 'title' from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m limit 1)
                     = 'Bob Builder', 'kind-null row title is the sender name');
select np_test.check((select m -> 'data' ->> 'type' || '|' || (m -> 'data' ->> 'group_id') || '|' || (m ->> 'thread_id')
                      from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m limit 1)
                     = 'expense|' || np_test.id('g_main') || '|' || np_test.id('g_main'), 'data type, group id and thread id');
select np_test.check((select bool_and(jsonb_typeof(v) = 'string')
                      from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m, jsonb_each(m -> 'data') d(k, v)),
                     'every data value is a string');

-- 2c. A kind row renders in the recipient's language (A = ja).
select np_test.reset_mark();
insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
values (np_test.id('A'), np_test.id('B'), 'comment', 'comment', 'Bob commented', np_test.id('g_main'),
        jsonb_build_object('sender', 'Bob Builder', 'description', 'Tea', 'preview', 'nice'));
select np_test.check((select m ->> 'body' from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m limit 1)
                     = (select x.body from public.render_notification('comment',
                          jsonb_build_object('sender', 'Bob Builder', 'description', 'Tea', 'preview', 'nice'), 'ja') x),
                     'kind row body rendered in Japanese');

-- 2d. A recipient with no tokens: nothing queued, insert still works.
select np_test.reset_mark();
insert into public.notifications (user_id, sender_id, type, message) values (np_test.id('C'), np_test.id('B'), 'expense', 'x');
select np_test.check((select count(*) from np_test.reqs('')) = 0, 'no tokens, no requests');

-- ---- 3. _render_chat_push ----------------------------------------------------------------------
select np_test.check((select title || '|' || body from public._render_chat_push(
                        jsonb_build_object('sender', 'Bob Builder', 'group_name', 'Trip', 'is_direct', false, 'preview', 'hi'), 1, 'en'))
                     = 'Trip|Bob: hi', 'normal group, one message');
select np_test.check((select title || '|' || body from public._render_chat_push(
                        jsonb_build_object('sender', 'Bob Builder', 'group_name', 'Trip', 'is_direct', false, 'preview', 'hi'), 3, 'en'))
                     = 'Trip (3)|Bob: hi', 'normal group, burst count in the title');
select np_test.check((select title || '|' || body from public._render_chat_push(
                        jsonb_build_object('sender', 'Bob Builder', 'group_name', 'Direct', 'is_direct', true, 'preview', 'yo'), 2, 'en'))
                     = 'Bob|yo', 'direct chat: sender as title, preview as body');
select np_test.check((select body from public._render_chat_push(
                        jsonb_build_object('sender', 'Deleted user', 'group_name', 'Trip', 'is_direct', false, 'preview', 'x'), 1, 'ja'))
                     = public._l10n('Deleted user', 'ja') || ': x', 'deleted sender localized');
select np_test.check((select body from public._render_chat_push(
                        jsonb_build_object('sender', null, 'group_name', 'Trip', 'preview', 'x'), 1, 'zh-Hant'))
                     = public._l10n('Someone', 'zh-Hant') || ': x', 'missing sender -> Someone (localized)');
select np_test.check((select body from public._render_chat_push(jsonb_build_object('sender', 'Bob', 'preview', ''), 1, 'en')) is null,
                     'empty preview -> nothing to send');
select np_test.check((select body from public._render_chat_push('"oops"'::jsonb, 1, 'en')) is null, 'non-object payload -> nothing');
select np_test.check((select title from public._render_chat_push(
                        jsonb_build_object('sender', 'Bob', 'preview', 'x', 'is_direct', false), 1, 'en')) = 'Xpenzes',
                     'missing group name -> Xpenzes');

-- ---- 4. flush_group_chat_pushes ----------------------------------------------------------------
delete from public.group_chat_push_queue where recipient_id in (select v from np_test.ids);
insert into public.group_chat_reads (group_id, user_id, muted) values (np_test.id('g_main'), np_test.id('M'), true);
-- M has a token too, so a wrongly sent push would show up.
insert into public.push_tokens (token, user_id, platform, apns_env) values (repeat('ef', 32), np_test.id('M'), 'ios', 'sandbox');

insert into public.group_chat_push_queue (recipient_id, group_id, message_count, payload, updated_at) values
  -- ready: A in g_main, 3 messages
  (np_test.id('A'), np_test.id('g_main'), 3,
   jsonb_build_object('kind', 'chat_message', 'group_id', np_test.id('g_main'), 'group_name', 'NP Main', 'is_direct', false,
                      'sender', 'Bob Builder', 'preview', 'see you', 'count', 3), now() - interval '20 seconds'),
  -- too fresh: A in g_direct
  (np_test.id('A'), np_test.id('g_direct'), 1,
   jsonb_build_object('sender', 'Bob Builder', 'group_name', 'Direct', 'is_direct', true, 'preview', 'wait'), now()),
  -- muted: M in g_main
  (np_test.id('M'), np_test.id('g_main'), 1,
   jsonb_build_object('sender', 'Bob Builder', 'group_name', 'NP Main', 'preview', 'muted'), now() - interval '20 seconds'),
  -- not an accepted member: N (pending) in g_main
  (np_test.id('N'), np_test.id('g_main'), 1,
   jsonb_build_object('sender', 'Bob Builder', 'group_name', 'NP Main', 'preview', 'pending'), now() - interval '20 seconds'),
  -- stale: B in g_main, 2 hours old
  (np_test.id('B'), np_test.id('g_main'), 1,
   jsonb_build_object('sender', 'Np A', 'group_name', 'NP Main', 'preview', 'old'), now() - interval '2 hours'),
  -- left the group: C was never in g_main
  (np_test.id('C'), np_test.id('g_main'), 1,
   jsonb_build_object('sender', 'Bob Builder', 'group_name', 'NP Main', 'preview', 'left'), now() - interval '20 seconds');

select np_test.reset_mark();
select np_test.check(public.flush_group_chat_pushes() = 1, 'exactly one chat push sent');
select np_test.check((select count(*) from np_test.reqs('send-push')) = 1, 'one native request for the chat push');
select np_test.check((select m ->> 'title' || '|' || (m ->> 'body') || '|' || (m -> 'data' ->> 'type') || '|' || (m ->> 'thread_id')
                      from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m where m ->> 'platform' = 'ios')
                     = 'NP Main (3)|Bob: see you|chat_message|chat-' || np_test.id('g_main'), 'chat push text, type and thread');
select np_test.check((select m -> 'data' ->> 'group_id' from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m limit 1)
                     = np_test.id('g_main')::text, 'chat push carries the group id');
select np_test.check(not exists (select 1 from np_test.reqs('send-push') r, jsonb_array_elements(r -> 'body' -> 'messages') m
                                 where m ->> 'token' = repeat('ef', 32)), 'muted member got nothing');
select np_test.check((select count(*) from public.group_chat_push_queue where recipient_id in (select v from np_test.ids)) = 1
                     and exists (select 1 from public.group_chat_push_queue where recipient_id = np_test.id('A') and group_id = np_test.id('g_direct')),
                     'only the fresh row is left in the queue');

-- Chat open -> dropped.
update public.group_chat_push_queue set updated_at = now() - interval '20 seconds'
where recipient_id = np_test.id('A') and group_id = np_test.id('g_direct');
insert into public.group_chat_reads (group_id, user_id, chat_open_until) values (np_test.id('g_direct'), np_test.id('A'), now() + interval '1 minute');
select np_test.reset_mark();
select np_test.check(public.flush_group_chat_pushes() = 0, 'open chat -> not sent');
select np_test.check(not exists (select 1 from public.group_chat_push_queue where recipient_id = np_test.id('A')), 'open-chat row dropped');

-- ---- 5. Schedule -------------------------------------------------------------------------------
select np_test.check((select count(*) from cron.job where jobname = 'flush-group-chat-pushes' and schedule = '* * * * *'
                      and command = 'select public.flush_group_chat_pushes()') = 1, 'cron job scheduled once');

do $$ begin raise notice 'ALL NATIVE PUSH TESTS PASSED'; end $$;
select 'ALL NATIVE PUSH TESTS PASSED' as result;

rollback;
