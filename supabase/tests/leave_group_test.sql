-- Tests for migrations/20261215120000_leave_group.sql (specs/leave-group.md).
-- One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh \
--     supabase/tests/leave_group_test.sql:supabase/migrations/20261215120000_leave_group.sql
--
-- Cast: A owns G "Tokyo trip"; B and C are members (in that order), D is a deleted account that
-- was a member. P is invited (pending). A paid a 3000 yen dinner split A/B/C 1000 each.
-- H is a second group: A owns it with B. Direct group F is A and B.

begin;

-- >>> MIGRATION <<<

create schema lg_test;
create table lg_test.ids (k text primary key, v uuid);
insert into lg_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'C', 'D', 'P', 'X', 'G', 'H', 'F']) k;
create function lg_test.id(p text) returns uuid language sql stable as $$ select v from lg_test.ids where k = p $$;
create function lg_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', lg_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', lg_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function lg_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'LEAVE GROUP TEST FAILED: %', what; end if; end $$;
create function lg_test.leave(p_who text, p_group text) returns text language plpgsql as $$
declare v text;
begin
  perform lg_test.act(p_who);
  v := public.leave_group(lg_test.id(p_group));
  execute 'reset role';
  return v;
end $$;
create function lg_test.member(p_who text, p_group text) returns boolean language sql stable as $$
  select exists (select 1 from public.group_members where group_id = lg_test.id(p_group) and user_id = lg_test.id(p_who)) $$;
-- Adds an expense through the RPC as p_by (the payer unless given): split as {key: amount}.
create function lg_test.add(p_by text, p_group text, p_desc text, p_amount numeric, p_currency text,
                            p_splits jsonb, p_pending boolean default false, p_category text default 'general',
                            p_frequency text default null) returns bigint
language plpgsql as $$
declare v bigint;
begin
  perform lg_test.act(p_by);
  v := (public.create_expense_with_splits(
          jsonb_build_object('group_id', lg_test.id(p_group), 'paid_by', lg_test.id(p_by), 'description', p_desc,
                             'amount', p_amount::text, 'currency', p_currency,
                             'exchange_rate_to_usd', case p_currency when 'JPY' then '0.0065' else '1' end,
                             'category', p_category, 'is_pending', p_pending),
          (select jsonb_agg(jsonb_build_object('user_id', lg_test.id(e.key), 'amount_owed', e.value)) from jsonb_each_text(p_splits) e),
          p_frequency) ->> 'id')::bigint;
  execute 'reset role';
  return v;
end $$;
create function lg_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlerrm; end $$;
grant usage on schema lg_test to authenticated;
grant select on all tables in schema lg_test to authenticated;
grant execute on all functions in schema lg_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-lg-' || substr(v::text, 1, 8) || '@example.invalid' from lg_test.ids where k in ('A', 'B', 'C', 'D', 'P', 'X');
update auth.users set deleted_at = now() where id = lg_test.id('D');
insert into public.profiles (id, full_name) select v, 'Lg ' || k from lg_test.ids where k in ('A', 'B', 'C', 'D', 'P', 'X');
update public.profiles set full_name = 'Deleted user' where id = lg_test.id('D');
insert into public.groups (id, name, created_by) values (lg_test.id('G'), 'Tokyo trip', lg_test.id('A'));
insert into public.groups (id, name, created_by) values (lg_test.id('H'), 'Flat', lg_test.id('A'));
insert into public.groups (id, name, created_by, is_direct) values (lg_test.id('F'), null, lg_test.id('A'), true);
insert into public.group_members (group_id, user_id, status)
  select lg_test.id('G'), lg_test.id(k), 'accepted' from unnest(array['A', 'B', 'C', 'D']) k;
insert into public.group_members (group_id, user_id, status) values (lg_test.id('G'), lg_test.id('P'), 'pending');
insert into public.group_members (group_id, user_id, status)
  select lg_test.id('H'), lg_test.id(k), 'accepted' from unnest(array['A', 'B']) k;
insert into public.group_members (group_id, user_id, status)
  select lg_test.id('F'), lg_test.id(k), 'accepted' from unnest(array['A', 'B']) k;

select lg_test.add('A', 'G', 'Dinner', 3000, 'JPY', '{"A": "1000", "B": "1000", "C": "1000"}');
-- A weekly cleaning A pays for B (stops when B leaves) and one C pays for C alone (keeps running).
select lg_test.add('A', 'G', 'Cleaning', 20, 'USD', '{"A": "10", "B": "10"}', false, 'general', 'weekly');
select lg_test.add('C', 'G', 'Gym', 10, 'USD', '{"C": "10"}', false, 'general', 'weekly');
-- What B has that leaving clears.
insert into public.group_chat_reads (group_id, user_id, last_read_at) values (lg_test.id('G'), lg_test.id('B'), now());
insert into public.notifications (user_id, sender_id, type, message, group_id)
  values (lg_test.id('B'), lg_test.id('A'), 'reminder', 'Pay up', lg_test.id('G')),
         (lg_test.id('B'), lg_test.id('A'), 'reminder', 'Flat rent', lg_test.id('H'));

-- ---------------------------------------------------------------- who can't
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
select lg_test.check(lg_test.fails($q$select public.leave_group(gen_random_uuid())$q$) = 'You need to be signed in',
                     'signed out rejected');
select lg_test.check(lg_test.leave('X', 'G') = 'not_member', 'stranger is not a member');
select lg_test.check(lg_test.leave('P', 'G') = 'not_member', 'pending invitee is not a member');
select lg_test.check(lg_test.leave('A', 'F') = 'direct_group', 'direct group cannot be left');
select lg_test.check(lg_test.leave('B', 'X') = 'not_member', 'unknown group');

-- ---------------------------------------------------------------- rule 2.1 balance
select lg_test.check(lg_test.leave('B', 'G') = 'balance_not_zero', 'B owes A: blocked');
select lg_test.check(lg_test.leave('A', 'G') = 'balance_not_zero', 'A is owed: blocked');
select lg_test.check(lg_test.member('B', 'G'), 'still a member after a blocked leave');

-- Direct delete of an accepted row is closed (rule 8); declining an invite still works.
select lg_test.act('B');
delete from public.group_members where group_id = lg_test.id('G') and user_id = lg_test.id('B');
reset role;
select lg_test.check(lg_test.member('B', 'G'), 'B cannot delete their own accepted row');
select lg_test.act('A');
delete from public.group_members where group_id = lg_test.id('G') and user_id = lg_test.id('A');
reset role;
select lg_test.check(lg_test.member('A', 'G'), 'the owner cannot delete their own row either');

create table lg_test.code as select invite_code as code from public.groups where id = lg_test.id('G');
grant select on lg_test.code to authenticated;
-- B settles: B pays A 1000 yen (the cleaning's first run is still open).
select lg_test.add('B', 'G', 'Settle up', 1000, 'JPY', '{"A": "1000"}', false, 'settlement');

-- ---------------------------------------------------------------- B leaves
select lg_test.check(lg_test.leave('B', 'G') = 'balance_not_zero', 'B still owes A the first $10 cleaning run');
select lg_test.add('B', 'G', 'Settle up', 10, 'USD', '{"A": "10"}', false, 'settlement');
select lg_test.check(lg_test.leave('B', 'G') = 'left', 'B leaves once square');
select lg_test.check(not lg_test.member('B', 'G'), 'B row gone');
select lg_test.check(lg_test.member('B', 'H') and lg_test.member('B', 'F'), 'other groups untouched');
select lg_test.check((select created_by from public.groups where id = lg_test.id('G')) = lg_test.id('A'), 'owner unchanged');
select lg_test.check((select count(*) from public.recurring_expenses where group_id = lg_test.id('G')) = 1
                     and exists (select 1 from public.recurring_expenses where description = 'Gym'),
                     'B''s repeating expense stopped, C''s kept');
select lg_test.check(not exists (select 1 from public.group_chat_reads where user_id = lg_test.id('B')), 'chat state gone');
select lg_test.check((select string_agg(message, ',') from public.notifications where user_id = lg_test.id('B')) = 'Flat rent',
                     'only G notifications removed');
select lg_test.check((select count(*) from public.expense_splits sp join public.expenses e on e.id = sp.expenses_id
                      where e.group_id = lg_test.id('G') and sp.user_id = lg_test.id('B')) = 2
                     and exists (select 1 from public.expenses where group_id = lg_test.id('G') and paid_by = lg_test.id('B')),
                     'past expenses and splits stay');
select lg_test.check((select invite_code from public.groups where id = lg_test.id('G')) = (select code from lg_test.code), 'leaving keeps the invite link');
select lg_test.check(lg_test.leave('B', 'G') = 'not_member', 'leaving twice');
select lg_test.act('B');
select lg_test.check(not exists (select 1 from public.expenses where group_id = lg_test.id('G')), 'B no longer reads G');
reset role;

-- ---------------------------------------------------------------- rule 2.2 pending
-- C settles the dinner, then adds a pending 5000 yen taxi split A/C.
select lg_test.add('C', 'G', 'Settle up', 1000, 'JPY', '{"A": "1000"}', false, 'settlement');
select lg_test.add('C', 'G', 'Taxi', 5000, 'JPY', '{"A": "2500", "C": "2500"}', true);
select lg_test.check(lg_test.leave('C', 'G') = 'pending_expense', 'C paid a pending expense: blocked');
select lg_test.check(lg_test.leave('A', 'G') = 'pending_expense', 'A has a share in it: blocked');
select lg_test.act('C');
select public.finalize_expense((select id from public.expenses where description = 'Taxi'),
  '{"amount": "5000", "exchange_rate_to_usd": "0.0065"}',
  jsonb_build_array(jsonb_build_object('user_id', lg_test.id('A'), 'amount_owed', '2500'),
                    jsonb_build_object('user_id', lg_test.id('C'), 'amount_owed', '2500')));
reset role;
select lg_test.check(lg_test.leave('C', 'G') = 'balance_not_zero', 'finalized: now a debt');
select lg_test.add('A', 'G', 'Settle up', 2500, 'JPY', '{"C": "2500"}', false, 'settlement');
select lg_test.check(lg_test.leave('C', 'G') = 'left', 'C leaves');
select lg_test.check(not exists (select 1 from public.recurring_expenses where group_id = lg_test.id('G')), 'C''s gym stopped');

-- ---------------------------------------------------------------- rule 2.3 last member
-- Only A and deleted D remain.
select lg_test.check(lg_test.leave('A', 'G') = 'last_member', 'A is the last real member');
select lg_test.check(lg_test.member('A', 'G'), 'A stays');

-- ---------------------------------------------------------------- rule 2.1 removed member
-- In H, X joins and owes B $15; owner A removes X. B's debt with X is out of Balances, so it
-- doesn't block B (B is square with everyone still in H).
insert into public.group_members (group_id, user_id, status) values (lg_test.id('H'), lg_test.id('X'), 'accepted');
select lg_test.add('B', 'H', 'Taxi', 15, 'USD', '{"X": "15"}');
select lg_test.check(lg_test.leave('B', 'H') = 'balance_not_zero', 'B is owed by member X: blocked');
select lg_test.act('A');
delete from public.group_members where group_id = lg_test.id('H') and user_id = lg_test.id('X');
reset role;
savepoint removed_member;
select lg_test.check(lg_test.leave('B', 'H') = 'left', 'debt with a removed member does not block');
rollback to savepoint removed_member;

-- ---------------------------------------------------------------- rule 3.2 owner hands over
select lg_test.check(lg_test.leave('A', 'H') = 'left', 'owner A leaves H');
select lg_test.check((select created_by from public.groups where id = lg_test.id('H')) = lg_test.id('B'), 'B owns H');
select lg_test.check(not lg_test.member('A', 'H'), 'A row gone from H');
select lg_test.check(lg_test.leave('B', 'H') = 'last_member', 'new owner B is last');

-- Owner still removes someone else directly; the invite link rotates then (unchanged behavior).
select lg_test.act('A');
delete from public.group_members where group_id = lg_test.id('G') and user_id = lg_test.id('P');
reset role;
select lg_test.check(not lg_test.member('P', 'G'), 'owner removed the pending invite');
-- A pending invitee declines by deleting their own row.
insert into public.group_members (group_id, user_id, status) values (lg_test.id('G'), lg_test.id('X'), 'pending');
select lg_test.act('X');
delete from public.group_members where group_id = lg_test.id('G') and user_id = lg_test.id('X');
reset role;
select lg_test.check(not lg_test.member('X', 'G'), 'invitee declined');

-- anon can't call it.
select lg_test.check(not has_function_privilege('anon', 'public.leave_group(uuid)', 'execute'), 'anon has no execute');

select 'ALL LEAVE GROUP TESTS PASSED';
rollback;
