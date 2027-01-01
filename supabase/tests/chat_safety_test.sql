-- Tests for migrations/20261228130000_chat_safety.sql (specs/chat-safety.md).
-- One transaction, ends in ROLLBACK.
--   supabase/tests/local/run.sh \
--     supabase/tests/chat_safety_test.sql:supabase/migrations/20261228130000_chat_safety.sql
-- (the migration is re-runnable, so this also works on a snapshot that includes it)

begin;

-- >>> MIGRATION <<<

create schema cs_test;
create table cs_test.ids (k text primary key, v uuid);
insert into cs_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'C', 'X', 'M', 'G', 'D']) k;
create table cs_test.vars (k text primary key, v bigint);
create function cs_test.id(p text) returns uuid language sql stable as $$ select v from cs_test.ids where k = p $$;
create function cs_test.v(p text) returns bigint language sql stable as $$ select v from cs_test.vars where k = p $$;
create function cs_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'CHAT SAFETY TEST FAILED: %', what; end if; end $$;
create function cs_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate; end $$;
create function cs_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', cs_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', cs_test.id(p)::text, true);
  set local role authenticated;
end $$;
create function cs_test.post(g text, p_body text, p_mentions uuid[] default '{}') returns bigint language plpgsql as $$
declare v bigint;
begin
  insert into public.group_messages (group_id, body, mentions) values (cs_test.id(g), p_body, p_mentions) returning id into v;
  return v;
end $$;
create function cs_test.expense(g text, p_payer text, p_other text, p_desc text, p_category text default 'food') returns bigint language sql as $$
  select (public.create_expense_with_splits(
    jsonb_build_object('group_id', cs_test.id(g), 'paid_by', cs_test.id(p_payer), 'description', p_desc, 'amount', '10.00',
                       'currency', 'USD', 'exchange_rate_to_usd', '1', 'category', p_category),
    jsonb_build_array(jsonb_build_object('user_id', cs_test.id(p_other), 'amount_owed', '10.00'))) ->> 'id')::bigint $$;
create function cs_test.notes(p text, p_kind text) returns int language sql stable security definer as $$
  select count(*)::int from public.notifications where user_id = cs_test.id(p) and kind = p_kind $$;
grant usage on schema cs_test to authenticated, anon;
grant select, insert on all tables in schema cs_test to authenticated, anon;
grant execute on all functions in schema cs_test to authenticated, anon;

-- A, B and C share G. A and B are friends with a 1:1 group D. X shares nothing. M moderates.
insert into auth.users (id, email, encrypted_password) select v, lower(k) || '-cs-' || substr(v::text, 1, 8) || '@example.invalid', ''
  from cs_test.ids where k in ('A', 'B', 'C', 'X', 'M');
insert into public.profiles (id, full_name, username) select v, 'Cs' || k || ' Person', 'cs_' || lower(k) || '_' || substr(v::text, 1, 8)
  from cs_test.ids where k in ('A', 'B', 'C', 'X', 'M');
insert into public.groups (id, name, created_by, is_direct) values
  (cs_test.id('G'), 'CS Group', cs_test.id('A'), false), (cs_test.id('D'), 'Direct', cs_test.id('A'), true);
insert into public.group_members (group_id, user_id, status) values
  (cs_test.id('G'), cs_test.id('A'), 'accepted'), (cs_test.id('G'), cs_test.id('B'), 'accepted'),
  (cs_test.id('G'), cs_test.id('C'), 'accepted'),
  (cs_test.id('D'), cs_test.id('A'), 'accepted'), (cs_test.id('D'), cs_test.id('B'), 'accepted');
insert into public.friends (user_id, friend_id, status) values
  (cs_test.id('A'), cs_test.id('B'), 'accepted'), (cs_test.id('B'), cs_test.id('A'), 'accepted');
insert into public.moderators values (cs_test.id('M'));

-- ============================ structure ============================
select cs_test.check((select bool_and(relrowsecurity) from pg_class where oid in ('public.user_blocks'::regclass,
  'public.content_reports'::regclass, 'public.moderators'::regclass, 'public.blocked_terms'::regclass,
  'public.terms_acceptances'::regclass)), 'RLS enabled');
select cs_test.check(not has_table_privilege('authenticated', t, p), t || ' ' || p || ' closed')
  from unnest(array['public.content_reports', 'public.moderators', 'public.blocked_terms']) t,
       unnest(array['select', 'insert', 'update', 'delete']) p;
select cs_test.check(not has_table_privilege('authenticated', t, p), t || ' ' || p || ' closed')
  from unnest(array['public.user_blocks', 'public.terms_acceptances']) t, unnest(array['insert', 'update', 'delete']) p;
select cs_test.check(not has_function_privilege('anon', f, 'execute'), f || ' closed to anon')
  from unnest(array['public.block_user(uuid)', 'public.unblock_user(uuid)', 'public.get_blocked_users()',
    'public.report_content(text,text,text,text)', 'public.accept_terms(int)']) f;
select cs_test.check(not has_function_privilege('authenticated', f, 'execute'), f || ' server only')
  from unnest(array['public.resolve_report(bigint,text)', 'public.purge_content_reports()', 'public._is_blocked_pair(uuid,uuid)',
    'public._has_blocked_term(text)', 'public._is_blocked_direct_group(uuid,uuid)']) f;

-- ============================ before the block ============================
select cs_test.act('B');
insert into cs_test.vars values ('m1', cs_test.post('G', 'hi from B'));
insert into cs_test.vars values ('m2', cs_test.post('G', 'hey @CsA', array[cs_test.id('A')]));
select cs_test.act('A');
insert into cs_test.vars values ('e1', cs_test.expense('G', 'A', 'B', 'Lunch'));
select cs_test.act('B');
insert into public.expense_comments (expense_id, body) values (cs_test.v('e1'), 'B comments');
reset role;
select cs_test.check(cs_test.notes('A', 'comment') = 1 and cs_test.notes('A', 'chat_mention') = 1, 'notified before the block');
select cs_test.check((select payload ->> 'sender_id' from public.group_chat_push_queue
  where recipient_id = cs_test.id('A') and group_id = cs_test.id('G')) = cs_test.id('B')::text, 'push queued before the block');

-- ============================ blocking ============================
select cs_test.act('A');
select cs_test.check(cs_test.fails(format('select public.block_user(%L)', cs_test.id('A'))) = '22023', 'not yourself');
select cs_test.check(cs_test.fails(format('select public.block_user(%L)', gen_random_uuid())) = '22023', 'not nobody');
select public.block_user(cs_test.id('B'));
select public.block_user(cs_test.id('B'));
select cs_test.check((select array_agg(user_id) from public.get_blocked_users()) = array[cs_test.id('B')], 'blocked list');
select cs_test.check((select count(*) from public.user_blocks) = 1, 'reads own block');
select cs_test.check(not exists (select 1 from public.friends), 'friendship gone');
select cs_test.check(cs_test.notes('A', 'comment') = 0 and cs_test.notes('A', 'chat_mention') = 0, 'old notifications gone');
select cs_test.check(not exists (select 1 from public.group_messages where author_id = cs_test.id('B')), 'messages hidden (table)');
select cs_test.check(not exists (select 1 from public.get_group_messages(cs_test.id('G'))), 'messages hidden (rpc)');
select cs_test.check(not exists (select 1 from public.expense_comments), 'comments hidden');
select cs_test.check((select unread_count = 0 and last_message_at is null from public.get_group_chat_unread() where group_id = cs_test.id('G')), 'unread ignores them');
select cs_test.check(exists (select 1 from public.expenses where id = cs_test.v('e1')), 'expense stays');
select cs_test.check((select count(*) from public.get_pair_debts(array[cs_test.id('G')])) = 1, 'debt stays');
reset role;
select cs_test.check(not exists (select 1 from public.group_chat_push_queue where recipient_id = cs_test.id('A')), 'queued push gone');

-- The blocked person notices nothing in the shared group; everyone else still reads them.
select cs_test.act('B');
select cs_test.check(not exists (select 1 from public.user_blocks) and not exists (select 1 from public.get_blocked_users()), 'B can''t see the block');
insert into cs_test.vars values ('m3', cs_test.post('G', 'again @CsA', array[cs_test.id('A')]));
insert into public.expense_comments (expense_id, body, mentions) values (cs_test.v('e1'), 'B again', array[cs_test.id('A')]);
insert into public.notifications (user_id, sender_id, type, message, group_id)
  values (cs_test.id('A'), cs_test.id('B'), 'reminder', 'you owe me', cs_test.id('G'));
insert into public.notifications (user_id, sender_id, type, message, group_id)
  values (cs_test.id('A'), cs_test.id('B'), 'settlement', 'paid', cs_test.id('G'));
insert into cs_test.vars values ('e2', cs_test.expense('G', 'B', 'A', 'Taxi'));
select cs_test.act('A');
insert into cs_test.vars values ('m4', cs_test.post('G', 'A writes'));
select cs_test.check((select array_agg(id) from public.get_group_messages(cs_test.id('G'))) = array[cs_test.v('m4')], 'A sees only A');
select cs_test.act('C');
select cs_test.check((select count(*) from public.get_group_messages(cs_test.id('G'))) = 4, 'C sees all');
select cs_test.act('B');
select cs_test.check((select count(*) from public.get_group_messages(cs_test.id('G'))) = 4, 'B sees all, A''s too');
reset role;
select cs_test.check(cs_test.notes('A', 'chat_mention') = 0 and cs_test.notes('A', 'comment_mention') = 0
  and cs_test.notes('A', 'comment') = 0, 'no mention or comment notification');
select cs_test.check((select array_agg(type order by type) from public.notifications where user_id = cs_test.id('A')
  and sender_id = cs_test.id('B') and kind is null) = array['settlement'], 'reminder dropped, settlement kept');
select cs_test.check(cs_test.notes('A', 'expense_added') = 1, 'expense notification kept');
select cs_test.check(not exists (select 1 from public.group_chat_push_queue where recipient_id = cs_test.id('A')), 'no push queued');
select cs_test.check(exists (select 1 from public.group_chat_push_queue where recipient_id = cs_test.id('C')), 'C still gets one');

-- A deleted message's push never falls back to a blocked person's message.
delete from public.group_chat_push_queue;
select cs_test.act('C');
insert into cs_test.vars values ('m5', cs_test.post('G', 'C one'));
select cs_test.act('B');
insert into cs_test.vars values ('m6', cs_test.post('G', 'B hidden'));
select cs_test.act('C');
insert into cs_test.vars values ('m7', cs_test.post('G', 'C two'));
select public.delete_group_message(cs_test.v('m7'));
reset role;
select cs_test.check((select payload ->> 'preview' from public.group_chat_push_queue where recipient_id = cs_test.id('A')) = 'C one', 'push falls back past B');

-- Contact, both ways.
select cs_test.act('B');
select cs_test.check(cs_test.fails(format('insert into public.friends (user_id, friend_id, status) values (%L, %L, ''pending'')',
  cs_test.id('B'), cs_test.id('A'))) = 'BL403', 'B can''t send a request');
select cs_test.check(cs_test.fails('select cs_test.post(''D'', ''hello'')') = 'BL403', 'B can''t write 1:1');
select cs_test.check(cs_test.fails('select cs_test.expense(''D'', ''B'', ''A'', ''Rude'')') = 'BL403', 'B can''t add a 1:1 expense');
select cs_test.check(cs_test.fails('select cs_test.expense(''D'', ''B'', ''A'', ''Settlement'', ''settlement'')') is null, 'settling still works');
select cs_test.act('A');
select cs_test.check(cs_test.fails(format('insert into public.friends (user_id, friend_id, status) values (%L, %L, ''pending'')',
  cs_test.id('A'), cs_test.id('B'))) = 'BL403', 'A can''t send a request');
select cs_test.check(cs_test.fails('select cs_test.post(''D'', ''hello'')') = 'BL403', 'A can''t write 1:1');

-- Unblock: everything is back, except the friendship.
select public.unblock_user(cs_test.id('B'));
select cs_test.check((select count(*) from public.get_group_messages(cs_test.id('G'))) = 7, 'messages back');
select cs_test.check((select count(*) from public.expense_comments) = 2, 'comments back');
select cs_test.check(not exists (select 1 from public.friends), 'not friends again');
select cs_test.check(cs_test.fails('select cs_test.post(''D'', ''hello'')') is null, '1:1 works again');

-- ============================ word filter ============================
reset role;
select cs_test.check(public._has_blocked_term(t), 'blocked: ' || t) from unnest(array[
  'you FAGGOT', 'faggot123', 'f4ggot', 'go kill   yourself now', 'KYS', 'I''ll kill you', 'I' || chr(8217) || 'm going to rape you',
  chr(65323) || chr(65337) || chr(65331),                    -- full-width KYS
  'k' || chr(8203) || 'ys', E'\u6b7b\u306d', E'\u6b7b\u306d\u3088', E'\u6bba\u3059\u305e', E'\u53bb\u6b7b\u5427',
  E'\u6bba\u4e86\u4f60', E'\u6740\u4e86\u4f60', 'send nudes']) t;
select cs_test.check(not public._has_blocked_term(t), 'allowed: ' || t) from unnest(array[
  'Dinner', 'this is shit', 'fire retardant', 'Kike Hernandez', 'spicy tuna', 'Skyscraper', 'monkeys', 'niggle', 'snigger',
  'I could kill for a coffee', 'chink in the wall', 'raccoon', 'Scunthorpe', 'food porn', 'Dick Smith', 'cocktails', '',
  E'\u6b7b\u306d\u306a\u3044', E'\u652f\u90a3\u305d\u3070', E'\u30ed\u30de\u30f3\u30b3\u30e1\u30c7\u30a3',   -- can't die, ramen, rom-com
  E'\u5931\u53bb\u6b7b\u515a', E'\u8d85\u5e02', E'\u665a\u9910']) t;
select cs_test.check(not public._has_blocked_term(null), 'null is fine');

select cs_test.act('A');
select cs_test.check(cs_test.fails('select cs_test.post(''G'', ''kys'')') = 'OC422', 'message refused');
select cs_test.check(cs_test.fails(format('update public.group_messages set body = ''kys'' where id = %s', cs_test.v('m4'))) = 'OC422', 'message edit refused');
select cs_test.check(cs_test.fails(format('insert into public.expense_comments (expense_id, body) values (%s, ''kys'')', cs_test.v('e1'))) = 'OC422', 'comment refused');
select cs_test.check(cs_test.fails('select cs_test.expense(''G'', ''A'', ''B'', ''kys'')') = 'OC422', 'expense refused');
select cs_test.check(cs_test.fails(format('insert into public.groups (name, created_by) values (''kys'', %L)', cs_test.id('A'))) = 'OC422', 'group refused');
select cs_test.check(cs_test.fails(format('update public.groups set name = ''kys'' where id = %L', cs_test.id('G'))) = 'OC422', 'group rename refused');
select cs_test.check(cs_test.fails(format('update public.profiles set full_name = ''kys'' where id = %L', cs_test.id('A'))) = 'OC422', 'name refused');
-- Old text stays editable around it, and jobs aren't checked.
reset role;
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
update public.groups set description = 'kys' where id = cs_test.id('G');
select cs_test.act('A');
update public.groups set name = 'CS Group 2' where id = cs_test.id('G');
select cs_test.check((select name from public.groups where id = cs_test.id('G')) = 'CS Group 2', 'rename beside old text');

-- ============================ reports ============================
select cs_test.check(cs_test.fails(format('select public.report_content(''message'', %L, ''nonsense'')', cs_test.v('m1'))) = '23514', 'known reasons only');
select cs_test.check(cs_test.fails(format('select public.report_content(''photo'', %L, ''spam'')', cs_test.v('m1'))) = '22023', 'known kinds only');
select cs_test.check(cs_test.fails(format('select public.report_content(''message'', %L, ''spam'')', cs_test.v('m4'))) = '22023', 'not my own');
select cs_test.check(cs_test.fails('select public.report_content(''message'', ''abc'', ''spam'')') = 'RP404', 'not an id');
select public.report_content('message', cs_test.v('m1')::text, 'harassment', '  rude  ');
select public.report_content('message', cs_test.v('m1')::text, 'spam');
select public.report_content('expense', cs_test.v('e2')::text, 'other');
select public.report_content('person', upper(cs_test.id('B')::text), 'hate');
select public.report_content('comment', (select min(id)::text from public.expense_comments), 'spam');
select cs_test.act('X');
select cs_test.check(cs_test.fails(format('select public.report_content(''message'', %L, ''spam'')', cs_test.v('m1'))) = 'RP404', 'not from outside the group');
select cs_test.check(cs_test.fails(format('select public.report_content(''expense'', %L, ''spam'')', cs_test.v('e1'))) = 'RP404', 'nor an expense');
reset role;
select cs_test.check((select count(*) from public.content_reports) = 4, 'one row each, duplicates ignored');
select cs_test.check((select reported_user_id = cs_test.id('B') and reason = 'harassment' and details = 'rude' and snapshot ->> 'body' = 'hi from B'
  and snapshot ->> 'author_name' = 'CsB Person' and group_id = cs_test.id('G')
  from public.content_reports where kind = 'message'), 'keeps a copy');
select cs_test.check(cs_test.notes('M', 'content_report') = 4, 'moderator told');
select cs_test.check((select r.body is null from public.render_notification('content_report', '{"report_id": 1}', 'en') r), 'push uses the message');

-- Limit: 30 per 24 hours.
insert into public.content_reports (reporter_id, reported_user_id, kind, target_id, reason, snapshot)
  select cs_test.id('C'), cs_test.id('B'), 'person', 'filler' || n, 'spam', '{}' from generate_series(1, 30) n;
select cs_test.act('C');
select cs_test.check(cs_test.fails(format('select public.report_content(''person'', %L, ''spam'')', cs_test.id('B'))) = 'RP429', 'limited');
reset role;

-- Moderation.
select public.resolve_report((select id from public.content_reports where kind = 'message'), 'remove');
select cs_test.check((select deleted_at is not null and body = '' from public.group_messages where id = cs_test.v('m1')), 'message removed');
select cs_test.check((select status = 'removed' and closed_at is not null from public.content_reports where kind = 'message'), 'report closed');
select public.resolve_report((select id from public.content_reports where kind = 'comment'), 'remove');
select cs_test.check((select count(*) from public.expense_comments) = 1, 'comment removed');
select public.resolve_report((select id from public.content_reports where kind = 'expense'), 'remove');
select cs_test.check((select description = 'Removed' and amount = 10 from public.expenses where id = cs_test.v('e2')), 'expense keeps its amount');
select cs_test.check(not exists (select 1 from public.group_activity where description = 'Taxi'), 'activity text removed');
select cs_test.check(not exists (select 1 from public.notifications where params ->> 'description' = 'Taxi'), 'notification removed');
select public.resolve_report((select id from public.content_reports where kind = 'person' and reporter_id = cs_test.id('A')), 'suspend');
select cs_test.check((select banned_until = 'infinity' and deleted_at is null from auth.users where id = cs_test.id('B')), 'suspended');
select cs_test.check((select full_name = 'Removed name' and username is null from public.profiles where id = cs_test.id('B')), 'name removed');
select cs_test.check(cs_test.fails('select public.resolve_report(-1, ''dismiss'')') = 'P0001', 'unknown report');

update public.content_reports set closed_at = now() - interval '366 days' where kind = 'message';
select public.purge_content_reports();
select cs_test.check(not exists (select 1 from public.content_reports where kind = 'message')
  and exists (select 1 from public.content_reports where kind = 'comment'), 'purged after a year');

-- ============================ terms ============================
select cs_test.act('A');
select public.accept_terms(1);
select public.accept_terms(1);
select cs_test.check((select array_agg(version) from public.terms_acceptances) = array[1], 'accepted once');
select cs_test.act('C');
select cs_test.check(not exists (select 1 from public.terms_acceptances), 'own rows only');

-- ============================ account deletion ============================
select public.block_user(cs_test.id('A'));
select cs_test.act('A');
select public.block_user(cs_test.id('C'));
select cs_test.check(public.delete_my_account((select a.email from (select 'a-cs-' || substr(cs_test.id('A')::text, 1, 8) || '@example.invalid' as email) a)) = 'deleted', 'deleted');
reset role;
select cs_test.check(not exists (select 1 from public.user_blocks), 'blocks gone, both ways');
select cs_test.check(not exists (select 1 from public.terms_acceptances), 'terms record gone');
select cs_test.check(not exists (select 1 from public.content_reports where reporter_id = cs_test.id('A'))
  and exists (select 1 from public.content_reports where kind = 'comment' and reporter_id is null), 'reports lose the reporter');

select 'ALL CHAT SAFETY TESTS PASSED';
rollback;
