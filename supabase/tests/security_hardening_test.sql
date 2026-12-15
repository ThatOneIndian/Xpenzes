-- Tests for migrations/20261123120000_security_hardening.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261123120000_security_hardening.sql' \
--     supabase/tests/security_hardening_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Needs 20261117090000 (RLS) and 20261117160000 (reminder limit) already applied.
-- Cast: A owns G1, G2, G3. A and B are friends and share G1 + G2; A and D are friends;
-- C shares only G3 with A. DG is A and B's direct group.

begin;

-- >>> MIGRATION <<<

create schema sec_test;
create table sec_test.ids (k text primary key, v uuid);
insert into sec_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('D', gen_random_uuid()), ('G1', gen_random_uuid()), ('G2', gen_random_uuid()), ('G3', gen_random_uuid()),
  ('DG', gen_random_uuid());
create table sec_test.vals (k text primary key, v text);
create function sec_test.id(p text) returns uuid language sql stable as $$ select v from sec_test.ids where k = p $$;
create function sec_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', sec_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', sec_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function sec_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'SECURITY TEST FAILED: %', what; end if; end $$;
-- Expect a rejection: RLS (42501) or a raised error (P0001, returned as its message).
create function sec_test.must_fail(p_sql text, what text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when insufficient_privilege then return 'rls';
            when raise_exception then return sqlerrm;
  end;
  raise exception 'SECURITY TEST FAILED (expected rejection): %', what;
end $$;
create function sec_test.notify(p_type text, p_from text, p_to text, p_group text) returns void language plpgsql as $$
begin
  insert into public.notifications (user_id, sender_id, type, message, group_id)
  values (sec_test.id(p_to), sec_test.id(p_from), p_type, 'test', sec_test.id(p_group));
end $$;
create function sec_test.invite_code(p_group text) returns text language sql stable security definer as $$
  select invite_code from public.groups where id = sec_test.id(p_group) $$;
grant usage on schema sec_test to authenticated;
grant select on all tables in schema sec_test to authenticated;
grant execute on all functions in schema sec_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-sec-' || substr(v::text, 1, 8) || '@example.invalid' from sec_test.ids where k in ('A', 'B', 'C', 'D');
insert into public.profiles (id, full_name) select v, 'Sec ' || k from sec_test.ids where k in ('A', 'B', 'C', 'D');
insert into public.friends (user_id, friend_id, status) values
  (sec_test.id('A'), sec_test.id('B'), 'accepted'), (sec_test.id('B'), sec_test.id('A'), 'accepted'),
  (sec_test.id('A'), sec_test.id('D'), 'accepted'), (sec_test.id('D'), sec_test.id('A'), 'accepted');
insert into public.groups (id, name, created_by, is_direct)
  select v, k, sec_test.id('A'), k = 'DG' from sec_test.ids where k in ('G1', 'G2', 'G3', 'DG');
insert into public.group_members (group_id, user_id, status) values
  (sec_test.id('G1'), sec_test.id('A'), 'accepted'), (sec_test.id('G1'), sec_test.id('B'), 'accepted'),
  (sec_test.id('G2'), sec_test.id('A'), 'accepted'), (sec_test.id('G2'), sec_test.id('B'), 'accepted'),
  (sec_test.id('G3'), sec_test.id('A'), 'accepted'), (sec_test.id('G3'), sec_test.id('C'), 'accepted'),
  (sec_test.id('DG'), sec_test.id('A'), 'accepted'), (sec_test.id('DG'), sec_test.id('B'), 'accepted');

-- ───────── 1. Settlement notification cap ─────────
select sec_test.act_as('A');
select sec_test.notify('settlement', 'A', 'B', 'G1');
select sec_test.check(sec_test.must_fail($$select sec_test.notify('settlement', 'A', 'B', 'G1')$$, 'second settlement notice')
  = 'You already sent this person a payment notification in the last 8 hours.', 'settlement cap message');
-- Per pair, not per group: another shared group doesn't reset the allowance.
select sec_test.check(sec_test.must_fail($$select sec_test.notify('settlement', 'A', 'B', 'G2')$$, 'settlement notice via another group')
  like 'You already sent%', 'cap spans groups');
-- Other recipients and reminders have their own allowances.
select sec_test.notify('settlement', 'A', 'C', 'G3');
select sec_test.notify('reminder', 'A', 'B', 'G1');
reset role;
select sec_test.act_as('B');
select sec_test.notify('settlement', 'B', 'A', 'G1');
-- After 8 hours it's allowed again.
reset role;
update public.notifications set created_at = now() - interval '9 hours'
where sender_id = sec_test.id('A') and user_id = sec_test.id('B') and type = 'settlement';
select sec_test.act_as('A');
select sec_test.notify('settlement', 'A', 'B', 'G2');
reset role;

-- ───────── 2. Helpers answer only for the caller ─────────
select sec_test.act_as('C');
select sec_test.check(public._friend_status(sec_test.id('A'), sec_test.id('B')) is null, 'C cannot see A->B friendship');
select sec_test.check(not public._is_group_member(sec_test.id('G1'), sec_test.id('B')), 'C cannot probe G1 membership');
select sec_test.check(public._is_group_member(sec_test.id('G3'), sec_test.id('A')), 'C sees fellow member of G3');
select sec_test.check(public._is_group_member(sec_test.id('G3'), sec_test.id('C')), 'C sees own membership');
select sec_test.check(not public._is_direct_group(sec_test.id('DG')), 'C cannot probe direct group');
reset role;
select sec_test.act_as('A');
select sec_test.check(public._friend_status(sec_test.id('A'), sec_test.id('B')) = 'accepted', 'A sees own friendship');
select sec_test.check(public._friend_status(sec_test.id('B'), sec_test.id('A')) = 'accepted', 'A sees incoming side');
select sec_test.check(public._is_group_member(sec_test.id('G1'), sec_test.id('B')), 'A sees fellow member');
select sec_test.check(public._is_direct_group(sec_test.id('DG')), 'A sees own direct group');
-- Policies built on the helpers still allow and deny as before.
insert into public.group_members (group_id, user_id, status) values (sec_test.id('G1'), sec_test.id('D'), 'pending');
select sec_test.check(sec_test.must_fail(format('insert into public.group_members (group_id, user_id, status) values (%L, %L, %L)',
  sec_test.id('DG'), sec_test.id('D'), 'pending'), 'invite into a direct group') = 'rls', 'direct group still closed');
reset role;
select sec_test.act_as('C');
select sec_test.check(sec_test.must_fail(format('insert into public.group_members (group_id, user_id, status) values (%L, %L, %L)',
  sec_test.id('G3'), sec_test.id('B'), 'pending'), 'invite a non-friend') = 'rls', 'friend check still enforced');
select sec_test.check(sec_test.must_fail(format('insert into public.friends (user_id, friend_id, status) values (%L, %L, %L)',
  sec_test.id('C'), sec_test.id('A'), 'accepted'), 'self-accept a friendship') = 'rls', 'friend accept still guarded');
reset role;

-- ───────── 3. Removed members ─────────
insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd)
  values (sec_test.id('G1'), sec_test.id('B'), 'B paid', 20, 'USD', 1);
insert into sec_test.vals values ('E', (select max(id)::text from public.expenses where paid_by = sec_test.id('B')));
insert into public.expense_splits (expenses_id, user_id, amount_owed)
  values ((select v::bigint from sec_test.vals where k = 'E'), sec_test.id('A'), 10),
         ((select v::bigint from sec_test.vals where k = 'E'), sec_test.id('B'), 10);
insert into sec_test.vals values ('G1code', sec_test.invite_code('G1')), ('G2code', sec_test.invite_code('G2'));

select sec_test.act_as('B');
select sec_test.check(public._can_manage_expense((select v::bigint from sec_test.vals where k = 'E')), 'payer may manage while a member');
reset role;

-- The owner removes B from G1: the invite link resets.
select sec_test.act_as('A');
delete from public.group_members where group_id = sec_test.id('G1') and user_id = sec_test.id('B');
select sec_test.check(sec_test.invite_code('G1') <> (select v from sec_test.vals where k = 'G1code'), 'removal resets invite code');
reset role;

select sec_test.act_as('B');
select sec_test.check(not public._can_manage_expense((select v::bigint from sec_test.vals where k = 'E')), 'removed payer cannot manage');
select sec_test.check(sec_test.must_fail(format('select public.update_expense_with_splits(%s, %L::jsonb, %L::jsonb)',
  (select v from sec_test.vals where k = 'E'),
  json_build_object('paid_by', sec_test.id('B'), 'description', 'edited', 'amount', 20, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  json_build_array(json_build_object('user_id', sec_test.id('A'), 'amount_owed', 20))), 'removed payer edits')
  like 'Only the person who paid%', 'edit blocked');
select sec_test.check(sec_test.must_fail(format('select public.delete_expense(%s)', (select v from sec_test.vals where k = 'E')),
  'removed payer deletes') like 'Only the person who paid%', 'delete blocked');
select sec_test.check(sec_test.must_fail(format('select public.join_group_by_invite(%L)', (select v from sec_test.vals where k = 'G1code')),
  'rejoin with old link') = 'This invite link is invalid or has been reset', 'old link dead');
-- Leaving a group yourself keeps its link.
select public.leave_group(sec_test.id('G2'));  -- 20261215120000: direct deletes of an accepted row are closed
select sec_test.check(sec_test.invite_code('G2') = (select v from sec_test.vals where k = 'G2code'), 'leaving keeps invite code');
reset role;

-- The owner (still a member) can still delete it.
select sec_test.act_as('A');
select public.delete_expense((select v::bigint from sec_test.vals where k = 'E'));
reset role;
select sec_test.check(not exists (select 1 from public.expenses where id = (select v::bigint from sec_test.vals where k = 'E')), 'owner deleted it');

-- ───────── 4. Receipt uploads ─────────
-- (The storage API enforces the bucket's size and MIME limits; here we check they're set,
-- and test the path rule through RLS directly.)
select sec_test.check((select file_size_limit = 5242880 and allowed_mime_types = array['image/jpeg']
  from storage.buckets where id = 'receipts'), 'bucket limits set');
select sec_test.act_as('A');
insert into storage.objects (bucket_id, name) values ('receipts', sec_test.id('G3') || '/' || gen_random_uuid() || '.jpg');
select sec_test.check(sec_test.must_fail(format('insert into storage.objects (bucket_id, name) values (%L, %L)',
  'receipts', sec_test.id('G3') || '/evil.html'), 'upload a non-receipt name') = 'rls', 'path rule enforced');
select sec_test.check(sec_test.must_fail(format('insert into storage.objects (bucket_id, name) values (%L, %L)',
  'receipts', sec_test.id('G3') || '/' || gen_random_uuid() || '.jpg/x.jpg'), 'upload a nested path') = 'rls', 'nested path blocked');
reset role;
select sec_test.act_as('C');
select sec_test.check(sec_test.must_fail(format('insert into storage.objects (bucket_id, name) values (%L, %L)',
  'receipts', sec_test.id('G1') || '/' || gen_random_uuid() || '.jpg'), 'upload into a group C is not in') = 'rls', 'membership still required');
reset role;

-- ───────── Privileges ─────────
select sec_test.check(not has_function_privilege('authenticated', 'public._last_settlement_notice_at(uuid, uuid)', 'execute'), 'cap helper not callable');
select sec_test.check(not has_function_privilege('authenticated', 'public.enforce_settlement_notice_limit()', 'execute'), 'cap trigger not callable');
select sec_test.check(not has_function_privilege('authenticated', 'public.rotate_invite_on_member_removal()', 'execute'), 'rotate trigger not callable');
select sec_test.check(not has_function_privilege('anon', 'public.send_push_for_notification()', 'execute'), 'push trigger not callable by anon');

select 'ALL SECURITY HARDENING TESTS PASSED' as result;
rollback;
