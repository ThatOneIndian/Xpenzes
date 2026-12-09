-- Tests for migrations/20261209120000_notification-language.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261209120000_notification-language.sql' \
--     supabase/tests/notification_language_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Or against a throwaway local Postgres: supabase/tests/local/run.sh (see supabase/README.md).
-- Cast: A "Taro Yamada", B "Mei Lin", C "Chris Doe" share group G ("NL Group"). A and B also share
-- G2 and the direct (friend) group DG. D is only in H with C. N has no name. File is pure ASCII
-- (expected non-English text as U&'' escapes).

begin;

-- >>> MIGRATION <<<

create schema nl_test;
create table nl_test.ids (k text primary key, v uuid);
insert into nl_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('D', gen_random_uuid()), ('N', gen_random_uuid()),
  ('G', gen_random_uuid()), ('G2', gen_random_uuid()), ('DG', gen_random_uuid()), ('H', gen_random_uuid());
create table nl_test.vars (k text primary key, v bigint);
create function nl_test.id(p text) returns uuid language sql stable as $$ select v from nl_test.ids where k = p $$;
create function nl_test.v(p text) returns bigint language sql stable as $$ select v from nl_test.vars where k = p $$;
create function nl_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'NOTIFICATION LANGUAGE TEST FAILED: %', what; end if; end $$;
-- Runs a statement as the current role; returns null on success, else 'SQLSTATE: message'.
create function nl_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate || ': ' || sqlerrm; end $$;
create function nl_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
-- Become a test user (signed in, role authenticated).
create function nl_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', nl_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', nl_test.id(p)::text, true);
  set local role authenticated;
end $$;
-- A client insert into notifications (what the apps send).
create function nl_test.notify_sql(p_type text, p_kind text, p_from text, p_to text, p_group text, p_params jsonb,
  p_message text default 'client text') returns text language sql stable as $$
  select format('insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params) values (%L, %L, %L, %L, %L, %L, %L)',
    nl_test.id(p_to), nl_test.id(p_from), p_type, p_kind, p_message, nl_test.id(p_group), p_params) $$;
-- The newest notification for a recipient.
create function nl_test.last(p_to text) returns public.notifications language sql stable as $$
  select * from public.notifications where user_id = nl_test.id(p_to) order by id desc limit 1 $$;
create function nl_test.settle(p_group text, p_debtor text, p_creditor text, p_amount numeric, p_currency text, p_rate numeric)
returns bigint language sql as $$
  select (public.create_expense_with_splits(
    jsonb_build_object('group_id', nl_test.id(p_group), 'paid_by', nl_test.id(p_debtor), 'description', 'Settlement',
                       'amount', p_amount, 'currency', p_currency, 'exchange_rate_to_usd', p_rate, 'category', 'settlement'),
    jsonb_build_array(jsonb_build_object('user_id', nl_test.id(p_creditor), 'amount_owed', p_amount))) ->> 'id')::bigint $$;
create function nl_test.r(p_kind text, p_params jsonb, p_locale text) returns text language sql stable as $$
  select r.title || ' | ' || r.body from public.render_notification(p_kind, p_params, p_locale) r $$;
grant usage on schema nl_test to authenticated, anon;
grant select, insert on all tables in schema nl_test to authenticated, anon;
grant execute on all functions in schema nl_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-nl-' || substr(v::text, 1, 8) || '@example.invalid' from nl_test.ids where k in ('A', 'B', 'C', 'D', 'N');
insert into public.profiles (id, full_name) values
  (nl_test.id('A'), 'Taro Yamada'), (nl_test.id('B'), 'Mei Lin'), (nl_test.id('C'), 'Chris Doe'),
  (nl_test.id('D'), 'Dana'), (nl_test.id('N'), null);
insert into public.groups (id, name, created_by, is_direct) values
  (nl_test.id('G'), 'NL Group', nl_test.id('A'), false), (nl_test.id('G2'), 'NL Other', nl_test.id('A'), false),
  (nl_test.id('DG'), 'Direct', nl_test.id('A'), true), (nl_test.id('H'), 'NL H', nl_test.id('C'), false);
insert into public.group_members (group_id, user_id, status) values
  (nl_test.id('G'), nl_test.id('A'), 'accepted'), (nl_test.id('G'), nl_test.id('B'), 'accepted'),
  (nl_test.id('G'), nl_test.id('C'), 'accepted'), (nl_test.id('G'), nl_test.id('N'), 'accepted'),
  (nl_test.id('G2'), nl_test.id('A'), 'accepted'), (nl_test.id('G2'), nl_test.id('B'), 'accepted'),
  (nl_test.id('DG'), nl_test.id('A'), 'accepted'), (nl_test.id('DG'), nl_test.id('B'), 'accepted'),
  (nl_test.id('H'), nl_test.id('C'), 'accepted'), (nl_test.id('H'), nl_test.id('D'), 'accepted');

-- ============================ structure ============================
select nl_test.check(exists (select 1 from information_schema.columns where table_schema = 'public'
  and table_name = 'profiles' and column_name = 'locale' and data_type = 'text' and is_nullable = 'YES'), 'profiles.locale text null');
select nl_test.check(exists (select 1 from pg_constraint where conname = 'profiles_locale_valid'
  and conrelid = 'public.profiles'::regclass and convalidated), 'locale constraint');
select nl_test.check((select relrowsecurity from pg_class where oid = 'public.notification_strings'::regclass), 'notification_strings RLS on');
select nl_test.check(not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'notification_strings'), 'notification_strings has no policies');
select nl_test.check((select count(*) from public.notification_strings) = 39
  and (select count(distinct key) from public.notification_strings) = 13
  and (select array_agg(distinct locale order by locale) from public.notification_strings) = array['ja', 'zh-Hans', 'zh-Hant'],
  '13 keys x 3 locales seeded');
select nl_test.check(exists (select 1 from pg_trigger where tgname = 'notifications_fill_client_params'
  and tgrelid = 'public.notifications'::regclass), 'fill trigger exists');
select nl_test.check((select tgname from pg_trigger where tgrelid = 'public.notifications'::regclass and not tgisinternal
  and tgtype & 2 = 2 order by tgname limit 1) = 'notifications_fill_client_params', 'fill trigger runs before the limit triggers');
-- client privileges
select nl_test.check(has_function_privilege('authenticated', 'public.set_my_locale(text)', 'execute')
  and not has_function_privilege('anon', 'public.set_my_locale(text)', 'execute'), 'set_my_locale: authenticated only');
select nl_test.check(not has_function_privilege('authenticated', 'public.render_notification(text, jsonb, text)', 'execute')
  and not has_function_privilege('anon', 'public.render_notification(text, jsonb, text)', 'execute')
  and not has_function_privilege('authenticated', 'public._l10n(text, text)', 'execute')
  and not has_function_privilege('anon', 'public._l10n(text, text)', 'execute')
  and not has_function_privilege('authenticated', 'public._fill_placeholders(text, text[])', 'execute')
  and not has_function_privilege('authenticated', 'public._money_text(text, text)', 'execute')
  and not has_function_privilege('authenticated', 'public.fill_client_notification_params()', 'execute')
  and not has_function_privilege('anon', 'public.fill_client_notification_params()', 'execute'), 'helpers not executable by clients');
select nl_test.check(not has_table_privilege('authenticated', 'public.notification_strings', 'select')
  and not has_table_privilege('anon', 'public.notification_strings', 'select')
  and not has_table_privilege('authenticated', 'public.notification_strings', 'insert'), 'notification_strings not readable by clients');
select nl_test.act('A');
select nl_test.check(nl_test.fails('select count(*) from public.notification_strings') like '42501:%', 'authenticated cannot select notification_strings');
select nl_test.check(nl_test.fails($q$select * from public.render_notification('comment', '{}', 'ja')$q$) like '42501:%', 'authenticated cannot run render_notification');
reset role;

-- ============================ locale ============================
select nl_test.act('A');
select public.set_my_locale('ja');
select nl_test.check((select locale from public.profiles where id = nl_test.id('A')) = 'ja', 'own locale set via RPC');
select public.set_my_locale('zh-Hans');
select nl_test.check((select locale from public.profiles where id = nl_test.id('A')) = 'zh-Hans', 'zh-Hans');
select public.set_my_locale('zh-Hant');
select nl_test.check((select locale from public.profiles where id = nl_test.id('A')) = 'zh-Hant', 'zh-Hant');
select public.set_my_locale('en');
select nl_test.check((select locale from public.profiles where id = nl_test.id('A')) = 'en', 'en');
select nl_test.check(nl_test.fails($q$select public.set_my_locale(null)$q$) = '22023: Unsupported language', 'null rejected by RPC');
select nl_test.check(nl_test.fails($q$select public.set_my_locale('fr')$q$) = '22023: Unsupported language', 'fr rejected by RPC');
select nl_test.check(nl_test.fails($q$select public.set_my_locale('EN')$q$) = '22023: Unsupported language', 'case matters');
select nl_test.check(nl_test.fails($q$select public.set_my_locale('zh-hant')$q$) = '22023: Unsupported language', 'zh-hant rejected');
select nl_test.check((select locale from public.profiles where id = nl_test.id('A')) = 'en', 'locale unchanged after rejections');
select nl_test.check((select count(*) from public.profiles where id <> nl_test.id('A') and locale is not null
  and id in (select v from nl_test.ids)) = 0, 'RPC touched only the caller');
-- direct table update: own row under the existing policy; the check constraint guards the value
select nl_test.check(nl_test.rows($q$update public.profiles set locale = 'ja' where id = auth.uid()$q$) = 1, 'own locale by direct update');
select nl_test.check(nl_test.fails($q$update public.profiles set locale = 'fr' where id = auth.uid()$q$) like '23514:%profiles_locale_valid%', 'invalid locale rejected by the constraint');
select nl_test.check(nl_test.rows(format($q$update public.profiles set locale = 'ja' where id = %L$q$, nl_test.id('B'))) = 0, 'other user''s locale: 0 rows');
reset role;
select nl_test.check((select locale from public.profiles where id = nl_test.id('B')) is null, 'B locale untouched');
select nl_test.check(nl_test.fails($q$update public.profiles set locale = 'de' where id = (select v from nl_test.ids where k = 'B')$q$)
  like '23514:%', 'constraint applies to the server too');
-- signed out
select set_config('request.jwt.claims', '{"role": "anon"}', true), set_config('request.jwt.claim.sub', '', true);
set local role anon;
select nl_test.check(nl_test.fails($q$select public.set_my_locale('ja')$q$) like '42501:%', 'anon cannot execute set_my_locale');
reset role;
set local role authenticated;
select nl_test.check(nl_test.fails($q$select public.set_my_locale('ja')$q$) like '%You need to be signed in', 'no user: signed-in error');
reset role;

-- B reads Traditional Chinese, A Japanese, C English (null = never saved)
update public.profiles set locale = 'zh-Hant' where id = nl_test.id('B');
update public.profiles set locale = 'ja' where id = nl_test.id('A');

-- ============================ expense_added (create_expense_with_splits) ============================
insert into public.push_tokens (token, user_id) values ('ExponentPushToken[nl-test-b]', nl_test.id('B'));
select nl_test.act('A');
insert into nl_test.vars select 'e1', (public.create_expense_with_splits(
  jsonb_build_object('group_id', nl_test.id('G'), 'paid_by', nl_test.id('A'), 'description', 'Dinner',
                     'amount', 30, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', nl_test.id('A'), 'amount_owed', 0),
                    jsonb_build_object('user_id', nl_test.id('B'), 'amount_owed', 12.5),
                    jsonb_build_object('user_id', nl_test.id('C'), 'amount_owed', 17.5))) ->> 'id')::bigint;
reset role;
select nl_test.check((select count(*) from public.notifications where kind = 'expense_added'
  and (params ->> 'expense_id')::bigint = nl_test.v('e1')) = 2, 'one expense_added per share holder except the adder');
select nl_test.check((nl_test.last('B')).type = 'expense' and (nl_test.last('B')).kind = 'expense_added', 'B: type expense, kind expense_added');
select nl_test.check((nl_test.last('B')).params = jsonb_build_object(
  'sender', 'Taro Yamada', 'sender_id', nl_test.id('A'), 'expense_id', nl_test.v('e1'), 'group_id', nl_test.id('G'),
  'group_name', 'NL Group', 'is_direct', false, 'description', 'Dinner', 'amount', '12.50', 'currency', 'USD'), 'B: exact params');
select nl_test.check(jsonb_typeof((nl_test.last('B')).params -> 'expense_id') = 'number'
  and jsonb_typeof((nl_test.last('B')).params -> 'amount') = 'string', 'expense_id number, amount string');
select nl_test.check((nl_test.last('B')).message = 'Taro Yamada added "Dinner" ' || chr(8212) || ' your share is 12.50 USD', 'B: English message unchanged');
select nl_test.check((nl_test.last('C')).params ->> 'amount' = '17.50'
  and (nl_test.last('C')).message = 'Taro Yamada added "Dinner" ' || chr(8212) || ' your share is 17.50 USD', 'C: own share');
select nl_test.check(not exists (select 1 from public.notifications where user_id = nl_test.id('A') and kind = 'expense_added'), 'adder not notified');
-- push for B in Traditional Chinese, with kind in data
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb from net.http_request_queue q
  where q.url = 'https://exp.host/--/api/v2/push/send' order by q.id desc limit 1)
  = jsonb_build_array(jsonb_build_object('to', 'ExponentPushToken[nl-test-b]', 'title', U&'\65B0\652F\51FA',
      'body', U&'Taro \65B0\589E\4E86\300CDinner\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA $12.50', 'sound', 'default',
      'data', jsonb_build_object('type', 'expense', 'kind', 'expense_added', 'notificationId', (nl_test.last('B')).id))),
  'push to B: Traditional title and body, kind in data');

-- JPY: 0 decimals in params and message; description with a placeholder stays literal
select nl_test.act('A');
insert into nl_test.vars select 'e2', (public.create_expense_with_splits(
  jsonb_build_object('group_id', nl_test.id('G'), 'paid_by', nl_test.id('A'), 'description', 'Ramen {2} {1}',
                     'amount', 2400, 'currency', 'JPY', 'exchange_rate_to_usd', 0.0067),
  jsonb_build_array(jsonb_build_object('user_id', nl_test.id('A'), 'amount_owed', 1200),
                    jsonb_build_object('user_id', nl_test.id('B'), 'amount_owed', 1200))) ->> 'id')::bigint;
reset role;
select nl_test.check((nl_test.last('B')).params ->> 'amount' = '1200' and (nl_test.last('B')).params ->> 'currency' = 'JPY'
  and (nl_test.last('B')).params ->> 'description' = 'Ramen {2} {1}', 'JPY params');
select nl_test.check((nl_test.last('B')).message = 'Taro Yamada added "Ramen {2} {1}" ' || chr(8212) || ' your share is 1200 JPY', 'JPY message');
select nl_test.check(nl_test.r('expense_added', (nl_test.last('B')).params, 'en')
  = 'New Expense | Taro added "Ramen {2} {1}" ' || chr(8212) || U&' your share is \00A51200', 'placeholder in description stays literal');
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 ->> 'body' from net.http_request_queue q
  order by q.id desc limit 1) = U&'Taro \65B0\589E\4E86\300CRamen {2} {1}\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA \00A51200', 'push body JPY in zh-Hant');

-- direct group, sender without a name, settlement category writes nothing
select nl_test.act('B');
select public.create_expense_with_splits(
  jsonb_build_object('group_id', nl_test.id('DG'), 'paid_by', nl_test.id('B'), 'description', 'Coffee',
                     'amount', 7, 'currency', 'EUR', 'exchange_rate_to_usd', 1.1),
  jsonb_build_array(jsonb_build_object('user_id', nl_test.id('A'), 'amount_owed', 7)));
reset role;
select nl_test.check((nl_test.last('A')).params ->> 'group_name' = 'Direct' and ((nl_test.last('A')).params -> 'is_direct') = 'true'::jsonb
  and (nl_test.last('A')).params ->> 'amount' = '7.00' and (nl_test.last('A')).params ->> 'sender' = 'Mei Lin', 'direct group: is_direct true');
select nl_test.act('N');
select public.create_expense_with_splits(
  jsonb_build_object('group_id', nl_test.id('G'), 'paid_by', nl_test.id('N'), 'description', 'Snacks',
                     'amount', 4, 'currency', 'GBP', 'exchange_rate_to_usd', 1.3),
  jsonb_build_array(jsonb_build_object('user_id', nl_test.id('C'), 'amount_owed', 4)));
reset role;
select nl_test.check((nl_test.last('C')).params ? 'sender' and ((nl_test.last('C')).params -> 'sender') = 'null'::jsonb
  and (nl_test.last('C')).message = 'Someone added "Snacks" ' || chr(8212) || ' your share is 4.00 GBP', 'nameless sender: sender null, Someone');
select nl_test.check(nl_test.r('expense_added', (nl_test.last('C')).params, 'ja')
  = U&'\65B0\3057\3044\652F\51FA | \8AB0\304B\3055\3093\304C\300CSnacks\300D\3092\8FFD\52A0\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F\00A34.00\3067\3059', 'Someone in Japanese');
select nl_test.act('B');
insert into nl_test.vars select 's_g2', nl_test.settle('G2', 'B', 'A', 20, 'USD', 1);
reset role;
select nl_test.check(not exists (select 1 from public.notifications where (params ->> 'expense_id')::bigint = nl_test.v('s_g2')), 'settlement expense writes no notification');
delete from public.notifications where user_id in (select v from nl_test.ids);

-- ============================ forgery ============================
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'comment', 'A', 'B', 'G',
  jsonb_build_object('sender', 'Boss', 'description', 'x', 'preview', 'y'))) like '42501:%', 'client kind comment denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'expense_added', 'A', 'B', 'G',
  jsonb_build_object('sender', 'Boss', 'description', 'x', 'amount', '1.00', 'currency', 'USD'))) like '42501:%', 'client kind expense_added denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('comment', 'comment', 'A', 'B', 'G',
  jsonb_build_object('sender', 'Boss', 'description', 'x', 'preview', 'y'))) like '42501:%', 'client type+kind comment denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('expense', 'expense_added', 'A', 'B', 'G',
  jsonb_build_object('sender', 'Boss', 'description', 'x', 'amount', '1.00', 'currency', 'USD'))) like '42501:%', 'client type+kind expense_added denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', null, 'A', 'B', 'G',
  jsonb_build_object('sender', 'Boss'))) like '42501:%', 'kind null with params denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', 1))) = '22023: Invalid notification', 'kind settlement with type reminder denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'reminder', 'A', 'B', 'G',
  jsonb_build_object('amount', '5', 'currency', 'USD'))) = '22023: Invalid notification', 'kind reminder with type settlement denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'foo', 'A', 'B', 'G',
  jsonb_build_object('amount', '5', 'currency', 'USD'))) like '42501:%', 'unknown client kind denied');
-- someone else as sender, or a recipient outside the group
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'B', 'C', 'G',
  jsonb_build_object('amount', '5', 'currency', 'USD'))) is not null, 'cannot send as someone else');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'D', 'G',
  jsonb_build_object('amount', '5', 'currency', 'USD'))) is not null, 'recipient must be in the group');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'D', 'H',
  jsonb_build_object('amount', '5', 'currency', 'USD'))) = '22023: Invalid notification', 'sender must be in the group');
reset role;
select nl_test.check(not exists (select 1 from public.notifications where user_id in (select v from nl_test.ids)), 'nothing was written');

-- ============================ settlement ============================
-- B (debtor) pays A 30 USD in G and records it; B notifies A with a forged sender/amount/group.
select nl_test.act('B');
insert into nl_test.vars select 's1', nl_test.settle('G', 'B', 'A', 30, 'USD', 1);
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'B', 'A', 'G',
  jsonb_build_object('expense_id', nl_test.v('s1'), 'sender', 'Boss', 'sender_id', nl_test.id('C'), 'amount', '999.00',
                     'currency', 'GBP', 'group_name', 'Fake', 'is_direct', true, 'extra', 'x'), 'Fake text')) is null, 'B notifies A');
reset role;
select nl_test.check((nl_test.last('A')).kind = 'settlement' and (nl_test.last('A')).type = 'settlement', 'kind settlement');
select nl_test.check((nl_test.last('A')).params = jsonb_build_object(
  'sender', 'Mei Lin', 'sender_id', nl_test.id('B'), 'expense_id', nl_test.v('s1'), 'group_id', nl_test.id('G'),
  'group_name', 'NL Group', 'is_direct', false, 'amount', '30.00', 'currency', 'USD'), 'settlement params from the server');
select nl_test.check((nl_test.last('A')).message = 'Mei Lin posted a settlement payment of 30.00 USD with you in NL Group.', 'settlement message rewritten');
select nl_test.check(nl_test.r('settlement', (nl_test.last('A')).params, 'ja')
  = U&'\652F\6255\3044\3092\53D7\3051\53D6\308A\307E\3057\305F | Mei\3055\3093\304C\300CNL Group\300D\3067\3042\306A\305F\3068\306E$30.00\306E\7CBE\7B97\3092\8A18\9332\3057\307E\3057\305F\3002', 'A reads it in Japanese');
-- 8h limit still applies with kind set
select nl_test.act('B');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'B', 'A', 'G',
  jsonb_build_object('expense_id', nl_test.v('s1')))) like '%payment notification in the last 8 hours%', '8h settlement limit');
reset role;
-- the creditor can record it too (A is the split person); A notifies B
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('s1')))) is null, 'creditor side may notify');
reset role;
select nl_test.check((nl_test.last('B')).params ->> 'sender' = 'Taro Yamada' and (nl_test.last('B')).params ->> 'amount' = '30.00', 'creditor side params');
delete from public.notifications where user_id in (select v from nl_test.ids);

-- invalid inputs, all with the same generic error
select nl_test.act('A');
insert into nl_test.vars select 's_bc', nl_test.settle('G', 'B', 'C', 5, 'USD', 1);
insert into nl_test.vars select 's_multi', (public.create_expense_with_splits(
  jsonb_build_object('group_id', nl_test.id('G'), 'paid_by', nl_test.id('B'), 'description', 'Settlement', 'amount', 10,
                     'currency', 'USD', 'exchange_rate_to_usd', 1, 'category', 'settlement'),
  jsonb_build_array(jsonb_build_object('user_id', nl_test.id('A'), 'amount_owed', 5),
                    jsonb_build_object('user_id', nl_test.id('C'), 'amount_owed', 5))) ->> 'id')::bigint;
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_g2')))) = '22023: Invalid notification', 'settlement from another group');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('e1')))) = '22023: Invalid notification', 'non-settlement expense');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_bc')))) = '22023: Invalid notification', 'unrelated pair (B-C)');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'C', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_bc')))) = '22023: Invalid notification', 'unrelated pair (B-C) to C');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_multi')))) = '22023: Invalid notification', 'settlement with two splits');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('s1')::text))) = '22023: Invalid notification', 'expense_id as a string');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', 1.5))) = '22023: Invalid notification', 'fractional expense_id');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', -1))) = '22023: Invalid notification', 'missing expense');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  '{}'::jsonb)) = '22023: Invalid notification', 'no expense_id');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  null)) = '22023: Invalid notification', 'params null');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  '[1]'::jsonb)) = '22023: Invalid notification', 'params not an object');
reset role;

-- direct (friend) group: no group name; TWD has 0 decimals
select nl_test.act('B');
insert into nl_test.vars select 's_dg', nl_test.settle('DG', 'B', 'A', 350, 'TWD', 0.031);
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'B', 'A', 'DG',
  jsonb_build_object('expense_id', nl_test.v('s_dg')))) is null, 'direct settlement');
reset role;
select nl_test.check((nl_test.last('A')).params ->> 'amount' = '350' and ((nl_test.last('A')).params -> 'is_direct') = 'true'::jsonb
  and (nl_test.last('A')).params ->> 'group_name' = 'Direct', 'direct params');
select nl_test.check((nl_test.last('A')).message = 'Mei Lin posted a settlement payment of 350 TWD with you.', 'direct English message has no group');
select nl_test.check(nl_test.r('settlement', (nl_test.last('A')).params, 'zh-Hant')
  = U&'\5DF2\6536\5230\4ED8\6B3E | Mei \8A18\9304\4E86\8207\4F60\4E4B\9593 NT$350 \7684\7D50\6E05\4ED8\6B3E\3002', 'direct in zh-Hant');
delete from public.notifications where user_id in (select v from nl_test.ids);

-- ============================ reminder ============================
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'G',
  jsonb_build_object('amount', '30', 'currency', 'USD', 'sender', 'Boss', 'sender_id', nl_test.id('C'),
                     'group_name', 'Fake', 'expense_id', 1), 'Fake text')) is null, 'A reminds B');
reset role;
select nl_test.check((nl_test.last('B')).kind = 'reminder' and (nl_test.last('B')).params = jsonb_build_object(
  'sender', 'Taro Yamada', 'sender_id', nl_test.id('A'), 'group_id', nl_test.id('G'), 'group_name', 'NL Group',
  'is_direct', false, 'amount', '30.00', 'currency', 'USD'), 'reminder params from the server, fake sender ignored');
select nl_test.check((nl_test.last('B')).message = 'Taro Yamada sent a friendly reminder: you owe 30.00 USD in NL Group.', 'reminder message rewritten');
select nl_test.check(nl_test.r('reminder', (nl_test.last('B')).params, 'zh-Hant')
  = U&'\4ED8\6B3E\63D0\9192 | Taro \63D0\9192\4F60\FF1A\4F60\5728\300CNL Group\300D\4E2D\6B20 $30.00\3002', 'B reads it in Traditional');
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 from net.http_request_queue q order by q.id desc limit 1)
  @> jsonb_build_object('title', U&'\4ED8\6B3E\63D0\9192', 'body', U&'Taro \63D0\9192\4F60\FF1A\4F60\5728\300CNL Group\300D\4E2D\6B20 $30.00\3002',
                        'data', jsonb_build_object('type', 'reminder', 'kind', 'reminder')), 'reminder push in zh-Hant');
-- 24h limit still applies with kind set
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'G',
  jsonb_build_object('amount', '30', 'currency', 'USD'))) like '%reminder in the last 24 hours%', '24h reminder limit');
-- number amount, rounded to the currency's decimals
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'C', 'G',
  jsonb_build_object('amount', 1200.4, 'currency', 'JPY'))) is null, 'number amount accepted');
reset role;
select nl_test.check((nl_test.last('C')).params ->> 'amount' = '1200' and (nl_test.last('C')).params ->> 'sender' = 'Taro Yamada'
  and (nl_test.last('C')).message = 'Taro Yamada sent a friendly reminder: you owe 1200 JPY in NL Group.', 'JPY reminder rounded');
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'G2',
  jsonb_build_object('amount', '12.345', 'currency', 'EUR'))) is null, 'more decimals than the currency');
reset role;
select nl_test.check((nl_test.last('B')).params ->> 'amount' = '12.35' and (nl_test.last('B')).params ->> 'group_name' = 'NL Other', 'EUR rounded to 2');
-- bad inputs
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'DG', p)) = '22023: Invalid notification',
  'bad reminder ' || p::text)
from unnest(array[
  '{"amount": "0", "currency": "USD"}', '{"amount": "0.001", "currency": "USD"}', '{"amount": "0.4", "currency": "JPY"}',
  '{"amount": "-5", "currency": "USD"}', '{"amount": -5, "currency": "USD"}', '{"amount": "abc", "currency": "USD"}',
  '{"amount": "1e3", "currency": "USD"}', '{"amount": "1,000", "currency": "USD"}', '{"amount": " 5", "currency": "USD"}',
  '{"amount": "1234567890123", "currency": "USD"}', '{"amount": "5.12345", "currency": "USD"}',
  '{"amount": "5", "currency": "usd"}', '{"amount": "5", "currency": "XYZ"}', '{"amount": "5", "currency": "AUD"}',
  '{"amount": "5"}', '{"currency": "USD"}', '{"amount": null, "currency": "USD"}', '{"amount": true, "currency": "USD"}',
  '{"amount": "5", "currency": 1}', '{}']::jsonb[]) p;
-- direct group: no group name in the sentence
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'DG',
  jsonb_build_object('amount', '5', 'currency', 'USD'))) is null, 'direct reminder');
reset role;
select nl_test.check(((nl_test.last('B')).params -> 'is_direct') = 'true'::jsonb
  and (nl_test.last('B')).message = 'Taro Yamada sent a friendly reminder: you owe 5.00 USD.', 'direct reminder message');
select nl_test.check(nl_test.r('reminder', (nl_test.last('B')).params, 'zh-Hans') = U&'\4ED8\6B3E\63D0\9192 | Taro \63D0\9192\4F60\FF1A\4F60\6B20 $5.00\3002', 'direct reminder zh-Hans');
delete from public.notifications where user_id in (select v from nl_test.ids);

-- ============================ old app versions (kind null) ============================
select nl_test.act('B');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', null, 'B', 'A', 'G', null, 'Mei sent a friendly reminder: you owe $30.00 in NL Group.')) is null, 'legacy reminder accepted');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', null, 'B', 'A', 'G', null, 'Just posted a settlement payment of $30.00 with you in NL Group.')) is null, 'legacy settlement accepted');
reset role;
select nl_test.check((nl_test.last('A')).kind is null and (nl_test.last('A')).params is null
  and (nl_test.last('A')).message = 'Just posted a settlement payment of $30.00 with you in NL Group.', 'legacy row untouched');
insert into public.push_tokens (token, user_id) values ('ExponentPushToken[nl-test-a]', nl_test.id('A'));
select nl_test.act('B');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', null, 'B', 'A', 'G2', null, 'legacy text')) is null, 'legacy reminder in G2');
reset role;
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 from net.http_request_queue q order by q.id desc limit 1)
  = jsonb_build_object('to', 'ExponentPushToken[nl-test-a]', 'title', 'Mei Lin', 'body', 'legacy text', 'sound', 'default',
      'data', jsonb_build_object('type', 'reminder', 'kind', null, 'notificationId', (nl_test.last('A')).id)),
  'legacy push: sender name + message');
delete from public.notifications where user_id in (select v from nl_test.ids);

-- ============================ render_notification ============================
-- each kind in each language
select nl_test.check(nl_test.r(k, p, l) = e, 'render ' || k || ' ' || l || ': got ' || coalesce(nl_test.r(k, p, l), 'null'))
from (values
  ('expense_added', '{"sender": "Taro Yamada", "description": "Dinner", "amount": "12.50", "currency": "USD"}'::jsonb, 'en',
   'New Expense | Taro added "Dinner" ' || chr(8212) || ' your share is $12.50'),
  ('expense_added', '{"sender": "Taro Yamada", "description": "Dinner", "amount": "12.50", "currency": "USD"}', 'ja',
   U&'\65B0\3057\3044\652F\51FA | Taro\3055\3093\304C\300CDinner\300D\3092\8FFD\52A0\3057\307E\3057\305F \2014 \3042\306A\305F\306E\8CA0\62C5\984D\306F$12.50\3067\3059'),
  ('expense_added', '{"sender": "Taro Yamada", "description": "Dinner", "amount": "12.50", "currency": "USD"}', 'zh-Hans',
   U&'\65B0\652F\51FA | Taro \6DFB\52A0\4E86\201CDinner\201D\2014 \4F60\7684\5206\644A\91D1\989D\4E3A $12.50'),
  ('expense_added', '{"sender": "Taro Yamada", "description": "Dinner", "amount": "12.50", "currency": "USD"}', 'zh-Hant',
   U&'\65B0\652F\51FA | Taro \65B0\589E\4E86\300CDinner\300D\2014 \4F60\7684\5206\6524\91D1\984D\70BA $12.50'),
  ('settlement', '{"sender": "Mei Lin", "amount": "1200", "currency": "JPY", "group_name": "Trip", "is_direct": false}', 'en',
   U&'Payment Received | Mei posted a settlement payment of \00A51200 with you in Trip.'),
  ('settlement', '{"sender": "Mei Lin", "amount": "1200", "currency": "JPY", "group_name": "Trip", "is_direct": false}', 'ja',
   U&'\652F\6255\3044\3092\53D7\3051\53D6\308A\307E\3057\305F | Mei\3055\3093\304C\300CTrip\300D\3067\3042\306A\305F\3068\306E\00A51200\306E\7CBE\7B97\3092\8A18\9332\3057\307E\3057\305F\3002'),
  ('settlement', '{"sender": "Mei Lin", "amount": "1200", "currency": "JPY", "group_name": "Trip", "is_direct": false}', 'zh-Hans',
   U&'\5DF2\6536\5230\4ED8\6B3E | Mei \5728\201CTrip\201D\4E2D\8BB0\5F55\4E86\4E0E\4F60\4E4B\95F4 \00A51200 \7684\7ED3\7B97\4ED8\6B3E\3002'),
  ('settlement', '{"sender": "Mei Lin", "amount": "1200", "currency": "JPY", "group_name": "Trip", "is_direct": false}', 'zh-Hant',
   U&'\5DF2\6536\5230\4ED8\6B3E | Mei \5728\300CTrip\300D\4E2D\8A18\9304\4E86\8207\4F60\4E4B\9593 \00A51200 \7684\7D50\6E05\4ED8\6B3E\3002'),
  ('settlement', '{"sender": "Mei Lin", "amount": "350", "currency": "TWD", "group_name": "Direct", "is_direct": true}', 'en',
   'Payment Received | Mei posted a settlement payment of NT$350 with you.'),
  ('settlement', '{"sender": "Mei Lin", "amount": "350", "currency": "TWD", "group_name": "Direct", "is_direct": true}', 'ja',
   U&'\652F\6255\3044\3092\53D7\3051\53D6\308A\307E\3057\305F | Mei\3055\3093\304C\3042\306A\305F\3068\306ENT$350\306E\7CBE\7B97\3092\8A18\9332\3057\307E\3057\305F\3002'),
  ('settlement', '{"sender": "Mei Lin", "amount": "350", "currency": "TWD", "is_direct": true}', 'zh-Hans',
   U&'\5DF2\6536\5230\4ED8\6B3E | Mei \8BB0\5F55\4E86\4E0E\4F60\4E4B\95F4 NT$350 \7684\7ED3\7B97\4ED8\6B3E\3002'),
  ('settlement', '{"sender": "Mei Lin", "amount": "350", "currency": "TWD", "is_direct": true}', 'zh-Hant',
   U&'\5DF2\6536\5230\4ED8\6B3E | Mei \8A18\9304\4E86\8207\4F60\4E4B\9593 NT$350 \7684\7D50\6E05\4ED8\6B3E\3002'),
  ('reminder', '{"sender": "Mei Lin", "amount": "3.00", "currency": "EUR", "group_name": "Trip"}', 'en',
   U&'Payment Reminder | Mei sent a friendly reminder: you owe \20AC3.00 in Trip.'),
  ('reminder', '{"sender": "Mei Lin", "amount": "3.00", "currency": "EUR", "group_name": "Trip"}', 'ja',
   U&'\652F\6255\3044\306E\30EA\30DE\30A4\30F3\30C9 | Mei\3055\3093\304B\3089\306E\30EA\30DE\30A4\30F3\30C9\FF1A\300CTrip\300D\3067\20AC3.00\306E\652F\6255\3044\304C\6B8B\3063\3066\3044\307E\3059\3002'),
  ('reminder', '{"sender": "Mei Lin", "amount": "3.00", "currency": "EUR", "group_name": "Trip"}', 'zh-Hans',
   U&'\4ED8\6B3E\63D0\9192 | Mei \63D0\9192\4F60\FF1A\4F60\5728\201CTrip\201D\4E2D\6B20 \20AC3.00\3002'),
  ('reminder', '{"sender": "Mei Lin", "amount": "3.00", "currency": "EUR", "group_name": "Trip"}', 'zh-Hant',
   U&'\4ED8\6B3E\63D0\9192 | Mei \63D0\9192\4F60\FF1A\4F60\5728\300CTrip\300D\4E2D\6B20 \20AC3.00\3002'),
  ('reminder', '{"sender": "Mei Lin", "amount": "3.00", "currency": "GBP", "is_direct": true}', 'en',
   U&'Payment Reminder | Mei sent a friendly reminder: you owe \00A33.00.'),
  ('reminder', '{"sender": "Mei Lin", "amount": "3.00", "currency": "GBP", "is_direct": true}', 'ja',
   U&'\652F\6255\3044\306E\30EA\30DE\30A4\30F3\30C9 | Mei\3055\3093\304B\3089\306E\30EA\30DE\30A4\30F3\30C9\FF1A\00A33.00\306E\652F\6255\3044\304C\6B8B\3063\3066\3044\307E\3059\3002'),
  ('reminder', '{"sender": "Mei Lin", "amount": "3.00", "currency": "GBP", "is_direct": true}', 'zh-Hans',
   U&'\4ED8\6B3E\63D0\9192 | Mei \63D0\9192\4F60\FF1A\4F60\6B20 \00A33.00\3002'),
  ('reminder', '{"sender": "Mei Lin", "amount": "3.00", "currency": "GBP", "is_direct": true}', 'zh-Hant',
   U&'\4ED8\6B3E\63D0\9192 | Mei \63D0\9192\4F60\FF1A\4F60\6B20 \00A33.00\3002'),
  ('comment', '{"sender": "Chris Doe", "description": "Taxi", "preview": "ok"}', 'en',
   'New Comment | Chris commented on "Taxi": ok'),
  ('comment', '{"sender": "Chris Doe", "description": "Taxi", "preview": "ok"}', 'ja',
   U&'\65B0\3057\3044\30B3\30E1\30F3\30C8 | Chris\3055\3093\304C\300CTaxi\300D\306B\30B3\30E1\30F3\30C8\3057\307E\3057\305F: ok'),
  ('comment', '{"sender": "Chris Doe", "description": "Taxi", "preview": "ok"}', 'zh-Hans',
   U&'\65B0\8BC4\8BBA | Chris \8BC4\8BBA\4E86\201CTaxi\201D\FF1Aok'),
  ('comment', '{"sender": "Chris Doe", "description": "Taxi", "preview": "ok"}', 'zh-Hant',
   U&'\65B0\7559\8A00 | Chris \5728\300CTaxi\300D\7559\8A00\FF1Aok'),
  -- sender rules: null / blank -> Someone, exactly 'Deleted user' -> localized, first word otherwise
  ('comment', '{"sender": null, "description": "Taxi", "preview": "ok"}', 'en', 'New Comment | Someone commented on "Taxi": ok'),
  ('comment', '{"sender": "   ", "description": "Taxi", "preview": "ok"}', 'zh-Hant', U&'\65B0\7559\8A00 | \67D0\4EBA \5728\300CTaxi\300D\7559\8A00\FF1Aok'),
  ('comment', '{"sender": 42, "description": "Taxi", "preview": "ok"}', 'zh-Hans', U&'\65B0\8BC4\8BBA | \67D0\4EBA \8BC4\8BBA\4E86\201CTaxi\201D\FF1Aok'),
  ('comment', '{"sender": "Deleted user", "description": "Taxi", "preview": "ok"}', 'en', 'New Comment | Deleted user commented on "Taxi": ok'),
  ('comment', '{"sender": "Deleted user", "description": "Taxi", "preview": "ok"}', 'ja', U&'\65B0\3057\3044\30B3\30E1\30F3\30C8 | \524A\9664\3055\308C\305F\30E6\30FC\30B6\30FC\3055\3093\304C\300CTaxi\300D\306B\30B3\30E1\30F3\30C8\3057\307E\3057\305F: ok'),
  ('reminder', '{"sender": "Deleted user", "amount": "1", "currency": "USD", "is_direct": true}', 'zh-Hant', U&'\4ED8\6B3E\63D0\9192 | \5DF2\522A\9664\7684\4F7F\7528\8005 \63D0\9192\4F60\FF1A\4F60\6B20 $1.00\3002'),
  ('comment', '{"sender": "  Ana   Maria ", "description": "Taxi", "preview": "ok"}', 'en', 'New Comment | Ana commented on "Taxi": ok'),
  -- user text is never rescanned for placeholders
  ('comment', '{"sender": "{3}", "description": "{1} {2}", "preview": "{9}{"}', 'en', 'New Comment | {3} commented on "{1} {2}": {9}{'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": "{1}{2}"}', 'ja',
   U&'\652F\6255\3044\3092\53D7\3051\53D6\308A\307E\3057\305F | Mei\3055\3093\304C\300C{1}{2}\300D\3067\3042\306A\305F\3068\306E$5.00\306E\7CBE\7B97\3092\8A18\9332\3057\307E\3057\305F\3002'),
  -- unsupported / null locale -> English; amount re-formatted to the currency's decimals
  ('expense_added', '{"sender": "Taro", "description": "D", "amount": "3", "currency": "EUR"}', 'fr', 'New Expense | Taro added "D" ' || chr(8212) || U&' your share is \20AC3.00'),
  ('expense_added', '{"sender": "Taro", "description": "D", "amount": "3.5", "currency": "JPY"}', 'ZH-HANT', 'New Expense | Taro added "D" ' || chr(8212) || U&' your share is \00A54')
) t (k, p, l, e);
select nl_test.check(nl_test.r('expense_added', '{"sender": "Taro", "description": "D", "amount": "3", "currency": "USD"}', null)
  = 'New Expense | Taro added "D" ' || chr(8212) || ' your share is $3.00', 'null locale = English');
-- can't render -> both null
select nl_test.check(r.title is null and r.body is null, 'no render: ' || coalesce(k, 'null') || ' ' || coalesce(p::text, 'null'))
from (values
  ('foo', '{"sender": "A", "description": "D", "preview": "p"}'::jsonb),
  (null, '{"sender": "A", "description": "D", "preview": "p"}'),
  ('comment', null),
  ('comment', '"x"'),
  ('comment', '{"description": "D", "preview": "p"}'),                 -- sender key absent
  ('comment', '{"sender": "A", "preview": "p"}'),
  ('comment', '{"sender": "A", "description": "D"}'),
  ('comment', '{"sender": "A", "description": 5, "preview": "p"}'),
  ('expense_added', '{"sender": "A", "amount": "1", "currency": "USD"}'),
  ('expense_added', '{"sender": "A", "description": "D", "currency": "USD"}'),
  ('expense_added', '{"sender": "A", "description": "D", "amount": "x", "currency": "USD"}'),
  ('expense_added', '{"sender": "A", "description": "D", "amount": 1, "currency": "USD"}'),
  ('expense_added', '{"sender": "A", "description": "D", "amount": "1", "currency": "AUD"}'),
  ('expense_added', '{"sender": "A", "description": "D", "amount": "1", "currency": "usd"}'),
  ('settlement', '{"sender": "A", "amount": "1", "currency": "USD"}'),  -- not direct, no group name
  ('settlement', '{"sender": "A", "amount": "1", "currency": "USD", "is_direct": false, "group_name": null}'),
  ('reminder', '{"sender": "A", "amount": "1", "currency": "USD", "is_direct": "true"}'),
  ('reminder', '{"sender": "A", "currency": "USD", "group_name": "G"}'),
  ('reminder', '{"amount": "1", "currency": "USD", "group_name": "G"}')
) t (k, p), lateral public.render_notification(k, p, 'ja') r;

-- ============================ adversarial (QA) ============================
-- settlement: odd expense_id values, the sender's own split, someone else's settlement
select nl_test.act('A');
insert into nl_test.vars select 's_self', nl_test.settle('G', 'A', 'A', 5, 'USD', 1);
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_self')))) = '22023: Invalid notification', 'settlement whose split user is the sender');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'C', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_self')))) = '22023: Invalid notification', 'self settlement to a third person');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G', p::jsonb)) = '22023: Invalid notification', 'bad expense_id ' || p)
from unnest(array['{"expense_id": 1e30}', '{"expense_id": 9223372036854775808}', '{"expense_id": 1e400}', '{"expense_id": -9223372036854775809}',
  '{"expense_id": null}', '{"expense_id": true}', '{"expense_id": [1]}', '{"expense_id": {"a": 1}}', '{"expense_id": "123"}',
  '{"expense_id": 0}', '{"expense_id": 0.5}']) p;
-- someone else's pair in the same group (B pays C): A cannot use it for A->B / A->C; B and C can (they are the pair)
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_bc')))) = '22023: Invalid notification', 'A cannot reuse the B-C settlement towards B');
reset role;
select nl_test.act('C');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'C', 'B', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_bc')))) is null, 'the other side of a settlement may notify');
reset role;
select nl_test.check((nl_test.last('B')).params ->> 'sender' = 'Chris Doe' and (nl_test.last('B')).params ->> 'amount' = '5.00', 'C->B settlement params');
-- the same expense id through the other group (G2) is rejected (group mismatch)
select nl_test.act('B');
insert into nl_test.vars select 's_b2', nl_test.settle('G2', 'B', 'A', 8, 'USD', 1);
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'B', 'A', 'G',
  jsonb_build_object('expense_id', nl_test.v('s_b2')))) = '22023: Invalid notification', 'settlement of G2 sent as G');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'B', 'A', 'DG',
  jsonb_build_object('expense_id', nl_test.v('s_b2')))) = '22023: Invalid notification', 'settlement of G2 sent as DG');
-- forged extras are all replaced; nothing from the client survives except what the trigger derives
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'B', 'A', 'G2',
  jsonb_build_object('expense_id', nl_test.v('s_b2'), 'description', 'forged', 'preview', 'forged', 'kind', 'comment', 'amount', 1, 'is_direct', true),
  repeat('x', 5000))) is null, 'long client message with kind set is replaced');
reset role;
select nl_test.check((nl_test.last('A')).params = jsonb_build_object('sender', 'Mei Lin', 'sender_id', nl_test.id('B'), 'group_id', nl_test.id('G2'),
  'group_name', 'NL Other', 'is_direct', false, 'amount', '8.00', 'currency', 'USD', 'expense_id', nl_test.v('s_b2'))
  and char_length((nl_test.last('A')).message) < 100, 'forged extras gone, message rebuilt');
delete from public.notifications where user_id in (select v from nl_test.ids);

-- reminder: more bad / borderline amounts and currencies
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'DG', p::jsonb)) = '22023: Invalid notification', 'bad reminder ' || p)
from unnest(array[
  '{"amount": "30.", "currency": "USD"}', '{"amount": ".5", "currency": "USD"}', '{"amount": "5\n", "currency": "USD"}',
  '{"amount": "+5", "currency": "USD"}', '{"amount": "0.004", "currency": "JPY"}', '{"amount": "0.005", "currency": "JPY"}',
  '{"amount": "0.004", "currency": "TWD"}', '{"amount": 0.001, "currency": "USD"}', '{"amount": 0, "currency": "USD"}',
  '{"amount": 1e13, "currency": "USD"}', '{"amount": 1e-5, "currency": "USD"}', '{"amount": [5], "currency": "USD"}',
  '{"amount": {"v": 5}, "currency": "USD"}', '{"amount": "5", "currency": "USD "}', '{"amount": "5", "currency": "Usd"}',
  '{"amount": "5", "currency": ""}', '{"amount": "5", "currency": null}', '{"amount": "5", "currency": ["USD"]}',
  '{"amount": "", "currency": "USD"}', '{"amount": "00000000000000", "currency": "USD"}']) p;
-- borderline amounts that are accepted and how they are rounded
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'DG',
  '{"amount": "0.5", "currency": "JPY"}')) is null, '0.5 JPY rounds to 1');
reset role;
select nl_test.check((nl_test.last('B')).params ->> 'amount' = '1', '0.5 JPY -> 1');
delete from public.notifications where user_id in (select v from nl_test.ids);
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'DG',
  '{"amount": "0.005", "currency": "USD"}')) is null, '0.005 USD rounds to 0.01');
reset role;
select nl_test.check((nl_test.last('B')).params ->> 'amount' = '0.01', '0.005 USD -> 0.01');
delete from public.notifications where user_id in (select v from nl_test.ids);
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'DG',
  '{"amount": "999999999999.9999", "currency": "TWD"}')) is null, '12 digits + 4 decimals accepted');
reset role;
select nl_test.check((nl_test.last('B')).params ->> 'amount' = '1000000000000', '12 digit TWD rounded to 13 digits');
select nl_test.check(char_length((nl_test.last('B')).message) < 100, 'message fits');
delete from public.notifications where user_id in (select v from nl_test.ids);
-- kind / params combinations
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'DG', null)) = '22023: Invalid notification', 'kind reminder with params null');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'settlement', 'A', 'B', 'G', null)) = '22023: Invalid notification', 'kind settlement with params null');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', null, 'A', 'B', 'DG', '{}'::jsonb)) like '42501:%', 'kind null with params {} denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', null, 'A', 'B', 'G', '{}'::jsonb)) like '42501:%', 'settlement kind null with params {} denied');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', 'reminder', 'A', 'B', 'G', '{"amount": "5", "currency": "USD"}'::jsonb)) = '22023: Invalid notification', 'kind reminder with type settlement');
select nl_test.check(nl_test.fails(nl_test.notify_sql('expense', null, 'A', 'B', 'G', null)) like '42501:%', 'type expense denied for clients');
select nl_test.check(nl_test.fails(nl_test.notify_sql('comment', null, 'A', 'B', 'G', null)) like '42501:%', 'type comment denied for clients');
-- sender id and group checks
select nl_test.check(nl_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
  values (%L, null, 'reminder', 'reminder', 'x', %L, '{"amount": "5", "currency": "USD"}')$q$, nl_test.id('B'), nl_test.id('G'))) = '22023: Invalid notification', 'null sender_id');
select nl_test.check(nl_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
  values (%L, %L, 'reminder', 'reminder', 'x', null, '{"amount": "5", "currency": "USD"}')$q$, nl_test.id('B'), nl_test.id('A'))) = '22023: Invalid notification', 'null group_id');
select nl_test.check(nl_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
  values (%L, %L, 'reminder', 'reminder', 'x', %L, '{"amount": "5", "currency": "USD"}')$q$, nl_test.id('A'), nl_test.id('A'), nl_test.id('G'))) = '22023: Invalid notification', 'notify yourself');
select nl_test.check(nl_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
  values (null, %L, 'reminder', 'reminder', 'x', %L, '{"amount": "5", "currency": "USD"}')$q$, nl_test.id('A'), nl_test.id('G'))) = '22023: Invalid notification', 'null recipient');
reset role;
-- pending / removed members
insert into public.group_members (group_id, user_id, status) values (nl_test.id('G'), nl_test.id('D'), 'pending');
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'D', 'G', '{"amount": "5", "currency": "USD"}')) = '22023: Invalid notification', 'pending recipient');
reset role;
select nl_test.act('D');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'D', 'A', 'G', '{"amount": "5", "currency": "USD"}')) = '22023: Invalid notification', 'pending sender');
reset role;
update public.group_members set status = 'accepted' where group_id = nl_test.id('G') and user_id = nl_test.id('D');
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'D', 'G', '{"amount": "5", "currency": "USD"}')) is null, 'accepted member is a valid recipient');
reset role;
delete from public.group_members where group_id = nl_test.id('G') and user_id = nl_test.id('D');
select nl_test.act('D');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'D', 'A', 'G', '{"amount": "5", "currency": "USD"}')) = '22023: Invalid notification', 'removed sender');
reset role;
-- a nameless sender (N) is "Someone" in the message and null in params
select nl_test.act('N');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'N', 'A', 'G', '{"amount": "5", "currency": "USD"}')) is null, 'nameless sender can remind');
reset role;
select nl_test.check((nl_test.last('A')).params -> 'sender' = 'null'::jsonb and (nl_test.last('A')).message = 'Someone sent a friendly reminder: you owe 5.00 USD in NL Group.', 'nameless sender -> Someone');
select nl_test.check(nl_test.r('reminder', (nl_test.last('A')).params, 'ja') like U&'%| \8AB0\304B\3055\3093\304B\3089%', 'nameless sender in Japanese');
-- a sender whose name is huge: message is cut to 500 and still passes the policy
update public.profiles set full_name = repeat('W', 600) where id = nl_test.id('B');
select nl_test.act('B');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'B', 'C', 'G', '{"amount": "5", "currency": "USD"}')) is null, 'huge sender name');
reset role;
select nl_test.check(char_length((nl_test.last('C')).message) = 500, 'message cut to 500');
update public.profiles set full_name = 'Mei Lin' where id = nl_test.id('B');
delete from public.notifications where user_id in (select v from nl_test.ids);

-- updating notifications: neither the sender nor a stranger can touch a row; the recipient only their own
select nl_test.act('A');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'A', 'B', 'G', '{"amount": "5", "currency": "USD"}')) is null, 'A reminds B');
select nl_test.check(nl_test.rows(format($q$update public.notifications set kind = 'comment', params = '{"sender": "x"}', message = 'evil'
  where user_id = %L$q$, nl_test.id('B'))) = 0, 'sender cannot update the row they sent');
select nl_test.check(nl_test.rows(format($q$delete from public.notifications where user_id = %L$q$, nl_test.id('B'))) = 0, 'sender cannot delete it');
reset role;
select nl_test.check((nl_test.last('B')).kind = 'reminder' and (nl_test.last('B')).message <> 'evil', 'row unchanged after the sender tried');
select nl_test.act('C');
select nl_test.check(nl_test.rows(format($q$update public.notifications set kind = 'comment' where user_id = %L$q$, nl_test.id('B'))) = 0, 'stranger cannot update');
reset role;
-- the recipient may rewrite their own row (own display only; note, not a boundary)
select nl_test.act('B');
select nl_test.check(nl_test.fails(format($q$update public.notifications set kind = 'comment', params = '{"x": 1}' where user_id = %L$q$, nl_test.id('B'))) is null, 'recipient may rewrite their own row (own display only, not a boundary)');
reset role;
delete from public.notifications where user_id in (select v from nl_test.ids);

-- locale: more bad values
select nl_test.act('A');
select nl_test.check(nl_test.fails(format($q$select public.set_my_locale(%L)$q$, v)) = '22023: Unsupported language', 'set_my_locale rejects ' || quote_literal(v))
from unnest(array['zh-hans', 'zh_Hans', '', ' ', 'ja ', ' ja', 'EN', 'jp', 'en-US', 'zh']) v;
select nl_test.check(nl_test.fails(format($q$update public.profiles set locale = %L where id = auth.uid()$q$, v)) like '23514:%profiles_locale_valid%', 'constraint rejects ' || quote_literal(v))
from unnest(array['xx', '', 'EN', 'zh-hans', 'en-US']) v;
select nl_test.check((select locale from public.profiles where id = nl_test.id('A')) = 'ja', 'A still ja after all the rejections');
reset role;

-- _fill_placeholders
select nl_test.check(public._fill_placeholders(t, a) is not distinct from e, 'fill ' || coalesce(t, 'null'))
from (values
  ('{0}', array['a'], '{0}'), ('{10}', array['a'], '{10}'), ('{1', array['a'], '{1'), ('x{1', array['a'], 'x{1'), ('{', array['a'], '{'),
  ('{1}}', array['a'], 'a}'), ('{{1}}', array['a'], '{a}'), ('{a}', array['a'], '{a}'), ('{1}{1}', array['{2}', 'b'], '{2}{2}'),
  ('{2}', array['a'], '{2}'), ('{1}', array[null]::text[], '{1}'), ('{1}', null::text[], '{1}'), ('', array['a'], ''), (null, array['a'], null),
  ('{1} {2} {3}', array['x', '{3}', '{1}'], 'x {3} {1}'), ('{9}', array['1','2','3','4','5','6','7','8','nine'], 'nine'),
  (U&'{1}\3055\3093 {1}', array[U&'\5927'], U&'\5927\3055\3093 \5927')
) v (t, a, e);

-- push in the recipient's language
insert into public.push_tokens (token, user_id) values ('ExponentPushToken[nl-test-c]', nl_test.id('C'));
select nl_test.act('B');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'B', 'A', 'G', '{"amount": "12", "currency": "USD"}')) is null, 'B reminds A (ja)');
select nl_test.check(nl_test.fails(nl_test.notify_sql('reminder', 'reminder', 'B', 'C', 'G', '{"amount": "12", "currency": "USD"}')) is null, 'B reminds C (no locale)');
reset role;
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 from net.http_request_queue q
  where convert_from(q.body, 'utf8') like '%nl-test-a%' and convert_from(q.body, 'utf8') like '%$12.00%' order by q.id desc limit 1)
  @> jsonb_build_object('title', U&'\652F\6255\3044\306E\30EA\30DE\30A4\30F3\30C9',
    'body', U&'Mei\3055\3093\304B\3089\306E\30EA\30DE\30A4\30F3\30C9\FF1A\300CNL Group\300D\3067$12.00\306E\652F\6255\3044\304C\6B8B\3063\3066\3044\307E\3059\3002'), 'ja recipient gets Japanese push');
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 from net.http_request_queue q
  where convert_from(q.body, 'utf8') like '%nl-test-c%' order by q.id desc limit 1)
  @> jsonb_build_object('title', 'Payment Reminder', 'body', 'Mei sent a friendly reminder: you owe $12.00 in NL Group.',
    'data', jsonb_build_object('type', 'reminder', 'kind', 'reminder')), 'null-locale recipient gets English push');
-- a row with a kind that cannot render falls back to sender name + message
insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
  values (nl_test.id('A'), nl_test.id('B'), 'comment', 'comment', 'fallback text', nl_test.id('G'), '{"sender": "Mei Lin"}');
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 from net.http_request_queue q
  where convert_from(q.body, 'utf8') like '%fallback text%' order by q.id desc limit 1)
  @> jsonb_build_object('title', 'Mei Lin', 'body', 'fallback text'), 'unrenderable params: old title and body');
insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
  values (nl_test.id('A'), nl_test.id('B'), 'expense', 'some_future_kind', 'future text', nl_test.id('G'), '{"sender": "Mei Lin", "amount": "1", "currency": "USD", "group_name": "G"}');
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 from net.http_request_queue q
  where convert_from(q.body, 'utf8') like '%future text%' order by q.id desc limit 1)
  @> jsonb_build_object('title', 'Mei Lin', 'body', 'future text'), 'unknown kind: old title and body');
-- legacy row to a ja recipient is not translated
select nl_test.act('B');
select nl_test.check(nl_test.fails(nl_test.notify_sql('settlement', null, 'B', 'A', 'G', null, 'legacy settle text')) is null, 'legacy row to ja');
reset role;
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 from net.http_request_queue q
  where convert_from(q.body, 'utf8') like '%legacy settle text%' order by q.id desc limit 1)
  @> jsonb_build_object('title', 'Mei Lin', 'body', 'legacy settle text'), 'legacy row to ja recipient: old title and body');
delete from public.notifications where user_id in (select v from nl_test.ids);

-- render_notification: more odd shapes
select nl_test.check(nl_test.r(k, p, l) is not distinct from e, 'render ' || k || ' ' || p::text || ' ' || coalesce(l, 'null'))
from (values
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "is_direct": true, "group_name": null}'::jsonb, 'en', 'Payment Received | Mei posted a settlement payment of $5.00 with you.'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": "T"}', 'fr', 'Payment Received | Mei posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": "T"}', null, 'Payment Received | Mei posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": "T"}', '', 'Payment Received | Mei posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": "T"}', 'zh-hans', 'Payment Received | Mei posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": "T", "is_direct": 1}', 'en', 'Payment Received | Mei posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": "T", "is_direct": "true"}', 'en', 'Payment Received | Mei posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": 5}', 'en', null),
  ('settlement', '{"sender": "Mei", "amount": 5, "currency": "USD", "group_name": "T"}', 'en', null),
  ('settlement', '{"sender": {"a": 1}, "amount": "5", "currency": "USD", "group_name": "T"}', 'en', 'Payment Received | Someone posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": ["Mei"], "amount": "5", "currency": "USD", "group_name": "T"}', 'en', 'Payment Received | Someone posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": true, "amount": "5", "currency": "USD", "group_name": "T"}', 'en', 'Payment Received | Someone posted a settlement payment of $5.00 with you in T.'),
  ('settlement', '{"sender": "Mei", "amount": "5", "currency": "USD", "group_name": ""}', 'en', 'Payment Received | Mei posted a settlement payment of $5.00 with you in .'),
  ('settlement', '{"sender": "Mei", "amount": "-5", "currency": "USD", "group_name": "T"}', 'en', 'Payment Received | Mei posted a settlement payment of -$5.00 with you in T.'),
  ('settlement', '{"sender": "Mei", "amount": "1000000000000", "currency": "JPY", "group_name": "T"}', 'en', U&'Payment Received | Mei posted a settlement payment of \00A51000000000000 with you in T.'),
  ('comment', U&'{"sender": "\3000Taro\00A0Yamada", "description": "d", "preview": "p"}', 'en', 'New Comment | Taro commented on "d": p'),
  ('comment', '{"sender": "\t\n Taro", "description": "d", "preview": "p"}', 'en', 'New Comment | Taro commented on "d": p'),
  ('comment', '{"sender": ".", "description": "", "preview": ""}', 'en', 'New Comment | . commented on "": '),
  ('comment', '{"sender": "deleted user", "description": "d", "preview": "p"}', 'en', 'New Comment | deleted commented on "d": p'),
  ('comment', '{"sender": "Deleted user x", "description": "d", "preview": "p"}', 'en', 'New Comment | Deleted commented on "d": p'),
  ('comment', '{"sender": "Mei", "description": "d", "preview": "p", "extra": 1}', 'en', 'New Comment | Mei commented on "d": p'),
  ('expense_added', '{"sender": "Mei", "description": "d", "amount": "0", "currency": "USD"}', 'en', 'New Expense | Mei added "d" ' || chr(8212) || ' your share is $0.00'),
  ('expense_added', '{"sender": "Mei", "description": "d", "amount": "-0.004", "currency": "USD"}', 'en', 'New Expense | Mei added "d" ' || chr(8212) || ' your share is $0.00'),
  ('expense_added', '{"sender": "Mei", "description": "d", "amount": "1.2.3", "currency": "USD"}', 'en', null),
  ('expense_added', '{"sender": "Mei", "description": "d", "amount": "1,5", "currency": "USD"}', 'en', null),
  ('expense_added', '{"sender": "Mei", "description": "d", "amount": "12", "currency": "TWD"}', 'zh-Hans', U&'\65B0\652F\51FA | Mei \6DFB\52A0\4E86\201Cd\201D\2014 \4F60\7684\5206\644A\91D1\989D\4E3A NT$12'),
  ('reminder', '[]', 'en', null), ('reminder', '1', 'en', null), ('reminder', 'null', 'en', null), ('reminder', '{}', 'en', null)
) t (k, p, l, e);

-- ============================ comment trigger unchanged ============================
select nl_test.act('B');
insert into public.expense_comments (expense_id, body) values (nl_test.v('e1'), 'thanks {1}');
reset role;
select nl_test.check((nl_test.last('A')).kind = 'comment' and (nl_test.last('A')).type = 'comment'
  and (nl_test.last('A')).params ->> 'sender' = 'Mei Lin' and (nl_test.last('A')).params ->> 'preview' = 'thanks {1}', 'comment trigger still writes kind comment');
select nl_test.check(nl_test.r('comment', (nl_test.last('A')).params, 'ja') = U&'\65B0\3057\3044\30B3\30E1\30F3\30C8 | Mei\3055\3093\304C\300CDinner\300D\306B\30B3\30E1\30F3\30C8\3057\307E\3057\305F: thanks {1}', 'comment in Japanese');
select nl_test.check((select convert_from(q.body, 'utf8')::jsonb -> 0 from net.http_request_queue q
  where convert_from(q.body, 'utf8') like '%nl-test-a%' order by q.id desc limit 1)
  @> jsonb_build_object('to', 'ExponentPushToken[nl-test-a]', 'title', U&'\65B0\3057\3044\30B3\30E1\30F3\30C8',
                        'body', U&'Mei\3055\3093\304C\300CDinner\300D\306B\30B3\30E1\30F3\30C8\3057\307E\3057\305F: thanks {1}'), 'comment push in Japanese');

-- ============================ account deletion clears locale ============================
update public.profiles set locale = 'ja' where id = nl_test.id('C');
select nl_test.act('C');
select nl_test.check(public.delete_my_account('c-nl-' || substr(nl_test.id('C')::text, 1, 8) || '@example.invalid') = 'deleted', 'C deletes the account');
reset role;
select nl_test.check((select locale is null and full_name = 'Deleted user' from public.profiles where id = nl_test.id('C')), 'deleted account: locale cleared');

select 'ALL NOTIFICATION LANGUAGE TESTS PASSED' as result;
rollback;
