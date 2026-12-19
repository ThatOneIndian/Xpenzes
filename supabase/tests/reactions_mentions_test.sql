-- Tests for migrations/20261215170000_reactions_mentions.sql (specs/reactions-mentions.md).
-- One transaction, ends in ROLLBACK.
--   supabase/tests/local/run.sh \
--     supabase/tests/reactions_mentions_test.sql:supabase/migrations/20261215170000_reactions_mentions.sql

begin;

-- >>> MIGRATION <<<

create schema rm_test;
create table rm_test.ids (k text primary key, v uuid);
insert into rm_test.ids
  select k, gen_random_uuid() from unnest(array['A', 'B', 'C', 'D', 'P', 'X', 'Z', 'G', 'H', 'DG']) k;
create table rm_test.vars (k text primary key, v bigint);
create function rm_test.id(p text) returns uuid language sql stable as $$ select v from rm_test.ids where k = p $$;
create function rm_test.v(p text) returns bigint language sql stable as $$ select v from rm_test.vars where k = p $$;
create function rm_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'REACTIONS MENTIONS TEST FAILED: %', what; end if; end $$;
create function rm_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate || ': ' || sqlerrm; end $$;
create function rm_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
create function rm_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', rm_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', rm_test.id(p)::text, true);
  set local role authenticated;
end $$;
create function rm_test.ids_of(variadic p text[]) returns uuid[] language sql stable as $$
  select array_agg(rm_test.id(x) order by o) from unnest(p) with ordinality u(x, o) $$;
create function rm_test.comment(p_expense bigint, p_body text, p_mentions uuid[]) returns bigint language plpgsql as $$
declare v bigint;
begin insert into public.expense_comments (expense_id, body, mentions) values (p_expense, p_body, p_mentions) returning id into v; return v; end $$;
create function rm_test.post(p_group text, p_body text, p_mentions uuid[]) returns bigint language plpgsql as $$
declare v bigint;
begin insert into public.group_messages (group_id, body, mentions) values (rm_test.id(p_group), p_body, p_mentions) returning id into v; return v; end $$;
-- Notifications of one kind for a user about one item (comment_id or message_id).
create function rm_test.n(p_user text, p_kind text, p_item bigint) returns int language sql stable as $$
  select count(*)::int from public.notifications
  where user_id = rm_test.id(p_user) and kind = p_kind
    and coalesce(params ->> 'comment_id', params ->> 'message_id')::bigint = p_item $$;
grant usage on schema rm_test to authenticated, anon;
grant select, insert on all tables in schema rm_test to authenticated, anon;
grant execute on all functions in schema rm_test to authenticated, anon;

-- A B C D accepted in G; P pending in G; X in H only; Z accepted in G but a deleted account.
-- DG is a direct group of A and B.
insert into auth.users (id, email)
  select v, lower(k) || '-rm-' || substr(v::text, 1, 8) || '@example.invalid' from rm_test.ids where k not in ('G', 'H', 'DG');
update auth.users set deleted_at = now() where id = rm_test.id('Z');
insert into public.profiles (id, full_name) select v, 'Rm' || k || ' Person' from rm_test.ids where k not in ('G', 'H', 'DG');
insert into public.groups (id, name, created_by) values
  (rm_test.id('G'), 'RM Group', rm_test.id('A')), (rm_test.id('H'), 'RM Other', rm_test.id('X'));
insert into public.groups (id, name, created_by, is_direct) values (rm_test.id('DG'), 'RM Direct', rm_test.id('A'), true);
insert into public.group_members (group_id, user_id, status)
  select rm_test.id('G'), v, 'accepted' from rm_test.ids where k in ('A', 'B', 'C', 'D', 'Z');
insert into public.group_members (group_id, user_id, status) values
  (rm_test.id('G'), rm_test.id('P'), 'pending'), (rm_test.id('H'), rm_test.id('X'), 'accepted'),
  (rm_test.id('DG'), rm_test.id('A'), 'accepted'), (rm_test.id('DG'), rm_test.id('B'), 'accepted');

-- e1: A paid, B and C share. D is not on it.
select rm_test.act('A');
insert into rm_test.vars select 'e1', (public.create_expense_with_splits(
  jsonb_build_object('group_id', rm_test.id('G'), 'paid_by', rm_test.id('A'), 'description', 'Rm Dinner',
                     'amount', 20, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', rm_test.id('B'), 'amount_owed', 10),
                    jsonb_build_object('user_id', rm_test.id('C'), 'amount_owed', 10))) ->> 'id')::bigint;
insert into rm_test.vars select 'ed', (public.create_expense_with_splits(
  jsonb_build_object('group_id', rm_test.id('DG'), 'paid_by', rm_test.id('A'), 'description', 'Rm Direct',
                     'amount', 10, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', rm_test.id('B'), 'amount_owed', 10))) ->> 'id')::bigint;
reset role;
delete from public.notifications where user_id in (select v from rm_test.ids);

-- ============================ structure ============================
select rm_test.check((select relrowsecurity from pg_class where oid = 'public.expense_comment_reactions'::regclass)
  and (select relrowsecurity from pg_class where oid = 'public.group_message_reactions'::regclass), 'RLS enabled');
select rm_test.check((select count(*) from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public'
  and tablename in ('expense_comment_reactions', 'group_message_reactions')) = 2, 'reaction tables in realtime');
select rm_test.check(not has_function_privilege('authenticated', 'public._normalize_mentions(uuid[], uuid, uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.group_messages_after_write()', 'execute')
  and not has_function_privilege('anon', 'public.get_group_messages(uuid, bigint, int)', 'execute')
  and has_function_privilege('authenticated', 'public.get_group_messages(uuid, bigint, int)', 'execute'), 'function grants');
select rm_test.check(not has_table_privilege('anon', 'public.group_message_reactions', 'select')
  and not has_table_privilege('authenticated', 'public.group_message_reactions', 'update')
  and has_column_privilege('authenticated', 'public.group_messages', 'mentions', 'update')
  and has_column_privilege('authenticated', 'public.expense_comments', 'mentions', 'update')
  and not has_column_privilege('authenticated', 'public.group_messages', 'author_id', 'update'), 'table grants');

-- ============================ mention normalization ============================
select rm_test.act('A');
-- self, pending P, outsider X, deleted Z, duplicate B and a null are dropped; order kept
insert into rm_test.vars select 'c1', rm_test.comment(rm_test.v('e1'), '@RmD @RmB look',
  array[rm_test.id('D'), rm_test.id('A'), rm_test.id('P'), rm_test.id('B'), rm_test.id('X'), rm_test.id('Z'), rm_test.id('B'), null]);
select rm_test.check((select mentions from public.expense_comments where id = rm_test.v('c1')) = rm_test.ids_of('D', 'B'),
  'comment mentions normalized');
select rm_test.check(rm_test.fails(format($q$insert into public.expense_comments (expense_id, body, mentions)
  values (%s, 'many', array(select gen_random_uuid() from generate_series(1, 21)))$q$, rm_test.v('e1'))) like '23514:%at most 20%',
  '21 mentions rejected');
select rm_test.check(rm_test.fails(format($q$insert into public.expense_comments (expense_id, body, mentions)
  values (%s, 'twenty', array(select gen_random_uuid() from generate_series(1, 20)))$q$, rm_test.v('e1'))) is null,
  '20 unknown ids accepted (and dropped)');
-- direct group: always empty
insert into rm_test.vars select 'cd', rm_test.comment(rm_test.v('ed'), '@RmB hi', rm_test.ids_of('B'));
select rm_test.check((select mentions from public.expense_comments where id = rm_test.v('cd')) = '{}', 'no mentions in direct groups');
-- old clients (no mentions column sent)
insert into rm_test.vars select 'cold', rm_test.comment(rm_test.v('e1'), 'old client', null);
reset role;
select rm_test.check((select mentions from public.expense_comments where id = rm_test.v('cold')) = '{}', 'null mentions stored as {}');

-- ============================ comment mention notifications ============================
-- c1 mentioned D (not on the expense) and B (on it). B and D get comment_mention, not comment; C gets comment.
select rm_test.check(rm_test.n('D', 'comment_mention', rm_test.v('c1')) = 1, 'D mention notification');
select rm_test.check(rm_test.n('B', 'comment_mention', rm_test.v('c1')) = 1, 'B mention notification');
select rm_test.check(rm_test.n('B', 'comment', rm_test.v('c1')) = 0, 'B no plain comment notification');
select rm_test.check(rm_test.n('C', 'comment', rm_test.v('c1')) = 1, 'C plain comment notification');
select rm_test.check(rm_test.n('C', 'comment_mention', rm_test.v('c1')) = 0, 'C no mention notification');
select rm_test.check(rm_test.n('A', 'comment_mention', rm_test.v('c1')) = 0, 'author not notified');
select rm_test.check((select type || '|' || message || '|' || (params ->> 'description') || '|' || (params ->> 'preview')
  from public.notifications where user_id = rm_test.id('D') and kind = 'comment_mention')
  = 'comment|RmA Person mentioned you on "Rm Dinner": @RmD @RmB look|Rm Dinner|@RmD @RmB look', 'comment mention row');
select rm_test.check(rm_test.n('B', 'comment_mention', rm_test.v('cd')) = 0, 'direct group: no mention notification');

-- edit: remove D, add C -> D's mention gone, C gets one, B untouched (no re-notify)
select rm_test.act('A');
update public.expense_comments set body = '@RmC @RmB look', mentions = rm_test.ids_of('C', 'B') where id = rm_test.v('c1');
reset role;
select rm_test.check(rm_test.n('D', 'comment_mention', rm_test.v('c1')) = 0, 'removed mention deleted');
select rm_test.check(rm_test.n('C', 'comment_mention', rm_test.v('c1')) = 1, 'added mention notified');
select rm_test.check(rm_test.n('B', 'comment_mention', rm_test.v('c1')) = 1, 'kept mention not re-notified');
select rm_test.check((select edited_at is not null from public.expense_comments where id = rm_test.v('c1')), 'edit marked');
-- old client edit (body only) keeps mentions
select rm_test.act('A');
update public.expense_comments set body = '@RmC @RmB look again' where id = rm_test.v('c1');
reset role;
select rm_test.check((select mentions from public.expense_comments where id = rm_test.v('c1')) = rm_test.ids_of('C', 'B'), 'body-only edit keeps mentions');
select rm_test.check(rm_test.n('C', 'comment_mention', rm_test.v('c1')) = 1, 'body-only edit does not notify');
-- someone else can't change A's mentions
select rm_test.act('B');
select rm_test.check(rm_test.rows(format('update public.expense_comments set mentions = %L where id = %s', rm_test.ids_of('D'), rm_test.v('c1'))) = 0,
  'others cannot edit mentions');
-- delete removes comment and mention notifications
select rm_test.act('A');
delete from public.expense_comments where id = rm_test.v('c1');
reset role;
select rm_test.check((select count(*) from public.notifications where params ->> 'comment_id' = rm_test.v('c1')::text) = 0,
  'comment delete removes all its notifications');

-- ============================ comment reactions ============================
select rm_test.act('A');
insert into rm_test.vars select 'c2', rm_test.comment(rm_test.v('e1'), 'react to me', '{}');
select rm_test.act('B');
insert into public.expense_comment_reactions (comment_id, emoji) values (rm_test.v('c2'), U&'\+01F44D');
insert into public.expense_comment_reactions (comment_id, emoji) values (rm_test.v('c2'), U&'\2764\FE0F');
select rm_test.check(rm_test.fails(format($q$insert into public.expense_comment_reactions (comment_id, emoji) values (%s, %L)$q$,
  rm_test.v('c2'), U&'\+01F44D')) like '23505:%', 'duplicate reaction is a unique violation');
select rm_test.check(rm_test.fails(format($q$insert into public.expense_comment_reactions (comment_id, emoji) values (%s, 'x')$q$,
  rm_test.v('c2'))) like '23514:%', 'emoji outside the palette rejected');
select rm_test.check(rm_test.fails(format($q$insert into public.expense_comment_reactions (comment_id, emoji) values (%s, %L)$q$,
  rm_test.v('c2'), U&'\2764')) like '23514:%', 'heart without VS16 rejected');
-- user_id / group_id from the server
select rm_test.check(rm_test.fails(format($q$insert into public.expense_comment_reactions (comment_id, user_id, group_id, emoji) values (%s, %L, %L, %L)$q$,
  rm_test.v('c2'), rm_test.id('C'), rm_test.id('H'), U&'\+01F602')) is null, 'insert with forged fields');
reset role;
select rm_test.check((select user_id = rm_test.id('B') and group_id = rm_test.id('G') from public.expense_comment_reactions
  where comment_id = rm_test.v('c2') and emoji = U&'\+01F602'), 'user_id and group_id set by the server');
select rm_test.check((select count(*) from public.notifications where user_id = rm_test.id('A') and created_at >= now() and kind like '%react%') = 0,
  'reactions do not notify');
-- outsider, pending member
select rm_test.act('X');
select rm_test.check(rm_test.fails(format($q$insert into public.expense_comment_reactions (comment_id, emoji) values (%s, %L)$q$,
  rm_test.v('c2'), U&'\+01F44D')) like '42501:%', 'outsider cannot react');
select rm_test.check((select count(*) from public.expense_comment_reactions where comment_id = rm_test.v('c2')) = 0, 'outsider cannot read');
select rm_test.act('P');
select rm_test.check(rm_test.fails(format($q$insert into public.expense_comment_reactions (comment_id, emoji) values (%s, %L)$q$,
  rm_test.v('c2'), U&'\+01F44D')) like '42501:%', 'pending member cannot react');
-- C reads B's reactions but can't remove them
select rm_test.act('C');
select rm_test.check((select count(*) from public.expense_comment_reactions where comment_id = rm_test.v('c2')) = 3, 'member reads reactions');
select rm_test.check(rm_test.rows(format('delete from public.expense_comment_reactions where comment_id = %s', rm_test.v('c2'))) = 0,
  'cannot remove others'' reactions');
select rm_test.act('B');
select rm_test.check(rm_test.rows(format($q$delete from public.expense_comment_reactions where comment_id = %s and user_id = %L and emoji = %L$q$,
  rm_test.v('c2'), rm_test.id('B'), U&'\+01F44D')) = 1, 'remove own reaction');
-- cascade on comment delete
select rm_test.act('A');
delete from public.expense_comments where id = rm_test.v('c2');
reset role;
select rm_test.check((select count(*) from public.expense_comment_reactions where comment_id = rm_test.v('c2')) = 0, 'comment delete cascades');

-- ============================ chat mentions ============================
-- C muted the chat, D has it open.
insert into public.group_chat_reads (group_id, user_id, muted) values (rm_test.id('G'), rm_test.id('C'), true);
insert into public.group_chat_reads (group_id, user_id, chat_open_until) values (rm_test.id('G'), rm_test.id('D'), now() + interval '60 seconds');
select rm_test.act('A');
insert into rm_test.vars select 'm1', rm_test.post('G', '@RmB @RmC @RmD lunch?', rm_test.ids_of('B', 'C', 'D', 'A', 'X'));
reset role;
select rm_test.check((select mentions from public.group_messages where id = rm_test.v('m1')) = rm_test.ids_of('B', 'C', 'D'), 'message mentions normalized');
select rm_test.check(rm_test.n('B', 'chat_mention', rm_test.v('m1')) = 1, 'B chat mention');
select rm_test.check(rm_test.n('C', 'chat_mention', rm_test.v('m1')) = 1, 'muted C still gets the mention');
select rm_test.check(rm_test.n('D', 'chat_mention', rm_test.v('m1')) = 0, 'D with the chat open: no mention row');
select rm_test.check(not exists (select 1 from public.group_chat_push_queue where group_id = rm_test.id('G') and recipient_id = rm_test.id('B')),
  'mentioned B not in the batched push');
select rm_test.check((select type || '|' || message from public.notifications where user_id = rm_test.id('B') and kind = 'chat_mention')
  = 'chat_mention|RmA Person mentioned you in RM Group: @RmB @RmC @RmD lunch?', 'chat mention row');
-- a plain message still queues B
select rm_test.act('A');
insert into rm_test.vars select 'm2', rm_test.post('G', 'plain', '{}');
reset role;
select rm_test.check(exists (select 1 from public.group_chat_push_queue where group_id = rm_test.id('G') and recipient_id = rm_test.id('B')),
  'plain message queues B');
-- direct chat: no mentions
select rm_test.act('A');
insert into rm_test.vars select 'md', rm_test.post('DG', '@RmB', rm_test.ids_of('B'));
reset role;
select rm_test.check((select mentions from public.group_messages where id = rm_test.v('md')) = '{}', 'no chat mentions in direct groups');
-- edit: drop B and D -> B's mention row goes away
select rm_test.act('A');
update public.group_messages set body = '@RmC lunch?', mentions = rm_test.ids_of('C') where id = rm_test.v('m1');
reset role;
select rm_test.check(rm_test.n('B', 'chat_mention', rm_test.v('m1')) = 0, 'edit removes B mention');
-- edit: add D back (chat now closed for D) -> D notified
update public.group_chat_reads set chat_open_until = null where user_id = rm_test.id('D');
select rm_test.act('A');
update public.group_messages set body = '@RmC @RmD lunch?', mentions = rm_test.ids_of('C', 'D') where id = rm_test.v('m1');
reset role;
select rm_test.check(rm_test.n('D', 'chat_mention', rm_test.v('m1')) = 1, 'edit adds D mention');
select rm_test.check(rm_test.n('C', 'chat_mention', rm_test.v('m1')) = 1, 'edit does not re-notify C');

-- ============================ chat reactions + get_group_messages ============================
select rm_test.act('B');
insert into public.group_message_reactions (message_id, emoji) values (rm_test.v('m1'), U&'\+01F389');
select rm_test.act('C');
insert into public.group_message_reactions (message_id, emoji) values (rm_test.v('m1'), U&'\+01F389');
select rm_test.act('X');
select rm_test.check(rm_test.fails(format($q$insert into public.group_message_reactions (message_id, emoji) values (%s, %L)$q$,
  rm_test.v('m1'), U&'\+01F44D')) like '42501:%', 'outsider cannot react to a message');
select rm_test.act('A');
select rm_test.check((select jsonb_array_length(reactions) from public.get_group_messages(rm_test.id('G')) where id = rm_test.v('m1')) = 2,
  'get_group_messages returns reactions');
select rm_test.check((select reactions from public.get_group_messages(rm_test.id('G')) where id = rm_test.v('m2')) = '[]'::jsonb,
  'no reactions -> []');
select rm_test.check((select mentions from public.get_group_messages(rm_test.id('G')) where id = rm_test.v('m1')) = rm_test.ids_of('C', 'D'),
  'get_group_messages returns mentions');
-- soft delete: reactions, mentions and mention notifications go away; reacting is refused
select count(*) from public.delete_group_message(rm_test.v('m1'));
reset role;
select rm_test.check((select count(*) from public.group_message_reactions where message_id = rm_test.v('m1')) = 0, 'soft delete removes reactions');
select rm_test.check((select mentions from public.group_messages where id = rm_test.v('m1')) = '{}', 'soft delete clears mentions');
select rm_test.check((select count(*) from public.notifications where kind = 'chat_mention' and params ->> 'message_id' = rm_test.v('m1')::text) = 0,
  'soft delete removes mention notifications');
select rm_test.act('B');
select rm_test.check(rm_test.fails(format($q$insert into public.group_message_reactions (message_id, emoji) values (%s, %L)$q$,
  rm_test.v('m1'), U&'\+01F44D')) like '23514:%deleted%', 'cannot react to a deleted message');
reset role;

-- ============================ push text ============================
select rm_test.check((select title || '|' || body from public.render_notification('comment_mention',
  jsonb_build_object('sender', 'Sam Lee', 'description', 'Dinner', 'preview', '@Kai hi'), 'en'))
  = 'New Mention|Sam mentioned you on "Dinner": @Kai hi', 'render comment_mention en');
select rm_test.check((select title || '|' || body from public.render_notification('chat_mention',
  jsonb_build_object('sender', 'Sam Lee', 'group_name', 'Trip', 'preview', '@Kai hi'), 'en'))
  = 'New Mention|Sam mentioned you in Trip: @Kai hi', 'render chat_mention en');
select rm_test.check((select title || '|' || body from public.render_notification('chat_mention',
  jsonb_build_object('sender', 'Sam Lee', 'group_name', 'Trip', 'preview', 'hi'), 'ja'))
  = U&'\65B0\3057\3044\30E1\30F3\30B7\30E7\30F3|Sam\3055\3093\304CTrip\3067\3042\306A\305F\3092\30E1\30F3\30B7\30E7\30F3\3057\307E\3057\305F: hi',
  'render chat_mention ja');
select rm_test.check((select body from public.render_notification('chat_mention',
  jsonb_build_object('sender', 'Sam Lee', 'preview', 'hi'), 'en')) is null, 'chat_mention without group name falls back');
select rm_test.check((select title from public.render_notification('expense_finalized',
  jsonb_build_object('sender', 'Sam', 'description', 'Car', 'amount', '10', 'currency', 'USD'), 'en')) = 'Expense Finalized',
  'pending kinds still render');
-- clients can't forge mention notifications
select rm_test.act('A');
select rm_test.check(rm_test.fails(format($q$insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
  values (%L, %L, 'chat_mention', 'chat_mention', 'x', %L, '{}')$q$, rm_test.id('B'), rm_test.id('A'), rm_test.id('G'))) is not null,
  'client cannot write chat_mention');
reset role;

select 'ALL REACTIONS MENTIONS TESTS PASSED' as result;
rollback;
