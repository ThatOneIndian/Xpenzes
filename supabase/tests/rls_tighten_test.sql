-- Tests for migrations/20261117090000_tighten_rls.sql.
--
-- Runs the migration and ~70 checks in ONE transaction that ends in ROLLBACK, so no schema change
-- and no test data survives. The first failed check raises "RLS TEST FAILED: ..." and aborts.
-- Run as the `postgres` role:
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261117090000_tighten_rls.sql' \
--     supabase/tests/rls_tighten_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- (or paste the migration at the marker and run the whole file in the Supabase SQL editor).
--
-- Cast: A owns G1 (members A, B accepted; D pending invite). C owns G2 and is an outsider to G1.
-- F is A's friend outside G1. Friendships: A<->B, A<->D, A<->F accepted; C->A pending.

begin;

-- >>> MIGRATION <<<

-- ───────────── Test helpers ─────────────
-- A throwaway schema (rolled back with everything else). Not pg_temp: after SET ROLE
-- authenticated, functions and tables in postgres's temp schema aren't usable.
create schema rls_test;
create table rls_test.ids (k text primary key, v uuid);
create table rls_test.exp (k text primary key, v bigint);
create table rls_test.new_group (v uuid);

create function rls_test.id(p text) returns uuid language sql stable
as $$ select v from rls_test.ids where k = p $$;

create function rls_test.exp_id(p text) returns bigint language sql stable
as $$ select v from rls_test.exp where k = p $$;

-- Act as a signed-in user the way PostgREST does: role + JWT claims (read by auth.uid()).
create function rls_test.act_as(p text) returns void language plpgsql
as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', rls_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', rls_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;

create function rls_test.check(p_ok boolean, p_what text) returns void language plpgsql
as $$
begin
  if p_ok is not true then
    raise exception 'RLS TEST FAILED: %', p_what;
  end if;
end $$;

-- p_sql must be rejected with an RLS/privilege error (42501) or an RPC's own exception (P0001).
-- Any other error (a typo in a test, a missing column) propagates instead of counting as a pass.
create function rls_test.must_fail(p_sql text, p_what text) returns void language plpgsql
as $$
begin
  begin
    execute p_sql;
  exception
    when insufficient_privilege or raise_exception then return;
  end;
  raise exception 'RLS TEST FAILED (expected rejection): %', p_what;
end $$;

-- Runs an insert/update/delete and returns how many rows it touched (RLS filters silently).
create function rls_test.n(p_sql text) returns bigint language plpgsql
as $$
declare v bigint;
begin
  execute p_sql;
  get diagnostics v = row_count;
  return v;
end $$;

grant usage on schema rls_test to authenticated;
grant select, insert on all tables in schema rls_test to authenticated;
grant execute on all functions in schema rls_test to authenticated;

-- ───────────── Fixtures (as postgres, RLS bypassed) ─────────────
insert into rls_test.ids values
  ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('D', gen_random_uuid()), ('F', gen_random_uuid()), ('G1', gen_random_uuid()), ('G2', gen_random_uuid());

insert into auth.users (id, email)
select v, lower(k) || '+rlstest-' || substr(v::text, 1, 8) || '@example.invalid'
from rls_test.ids where k in ('A', 'B', 'C', 'D', 'F');

insert into public.profiles (id, username, full_name)
select v, 'rlstest_' || lower(k) || '_' || substr(v::text, 1, 8), 'Test ' || k
from rls_test.ids where k in ('A', 'B', 'C', 'D', 'F');

insert into public.groups (id, name, created_by) values
  (rls_test.id('G1'), 'G1', rls_test.id('A')),
  (rls_test.id('G2'), 'G2', rls_test.id('C'));

insert into public.group_members (group_id, user_id, status) values
  (rls_test.id('G1'), rls_test.id('A'), 'accepted'),
  (rls_test.id('G1'), rls_test.id('B'), 'accepted'),
  (rls_test.id('G1'), rls_test.id('D'), 'pending'),
  (rls_test.id('G2'), rls_test.id('C'), 'accepted');

insert into public.friends (user_id, friend_id, status) values
  (rls_test.id('A'), rls_test.id('B'), 'accepted'), (rls_test.id('B'), rls_test.id('A'), 'accepted'),
  (rls_test.id('A'), rls_test.id('D'), 'accepted'), (rls_test.id('D'), rls_test.id('A'), 'accepted'),
  (rls_test.id('A'), rls_test.id('F'), 'accepted'), (rls_test.id('F'), rls_test.id('A'), 'accepted'),
  (rls_test.id('C'), rls_test.id('A'), 'pending');

with e as (
  insert into public.expenses (group_id, paid_by, description, amount, currency, category)
  values (rls_test.id('G1'), rls_test.id('A'), 'G1 dinner', 30, 'USD', 'food') returning id)
insert into rls_test.exp select 'E1', id from e;
with e as (
  insert into public.expenses (group_id, paid_by, description, amount, currency, category)
  values (rls_test.id('G2'), rls_test.id('C'), 'G2 taxi', 10, 'USD', 'transport') returning id)
insert into rls_test.exp select 'E2', id from e;

insert into public.expense_splits (expenses_id, user_id, amount_owed) values
  (rls_test.exp_id('E1'), rls_test.id('A'), 15),
  (rls_test.exp_id('E1'), rls_test.id('B'), 15),
  (rls_test.exp_id('E2'), rls_test.id('C'), 10);

-- ───────────── C: outsider to G1 ─────────────
select rls_test.act_as('C');

-- Reads (counts limited to fixture rows so existing data never affects them)
select rls_test.check(not exists (select 1 from public.groups where id = rls_test.id('G1')), 'C cannot see G1');
select rls_test.check(exists (select 1 from public.groups where id = rls_test.id('G2')), 'C sees own G2');
select rls_test.check(not exists (select 1 from public.group_members where group_id = rls_test.id('G1')), 'C sees no G1 members');
select rls_test.check(not exists (select 1 from public.expenses where id = rls_test.exp_id('E1')), 'C cannot read E1');
select rls_test.check(exists (select 1 from public.expenses where id = rls_test.exp_id('E2')), 'C reads own-group expense E2');
select rls_test.check(not exists (select 1 from public.expense_splits where expenses_id = rls_test.exp_id('E1')), 'C cannot read E1 splits');
select rls_test.check((select count(*) from public.friends
                       where user_id in (select v from rls_test.ids) or friend_id in (select v from rls_test.ids)) = 1,
                      'C sees only the C->A request');

-- Writes that used to be open
select rls_test.must_fail(format($q$insert into public.expenses (group_id, paid_by, description, amount, currency) values (%L, %L, 'x', 1, 'USD')$q$, rls_test.id('G1'), rls_test.id('C')), 'C inserts expense into G1 directly');
select rls_test.must_fail(format($q$insert into public.expenses (group_id, paid_by, description, amount, currency) values (%L, %L, 'x', 1, 'USD')$q$, rls_test.id('G2'), rls_test.id('C')), 'C inserts expense into own G2 directly (RPC only)');
select rls_test.must_fail(format($q$insert into public.expense_splits (expenses_id, user_id, amount_owed) values (%s, %L, 1)$q$, rls_test.exp_id('E1'), rls_test.id('C')), 'C inserts a split directly');
select rls_test.must_fail(format($q$select public.create_expense_with_splits('{"group_id":"%s","paid_by":"%s","description":"x","amount":10,"currency":"USD"}'::jsonb, '[{"user_id":"%s","amount_owed":10}]'::jsonb)$q$, rls_test.id('G1'), rls_test.id('C'), rls_test.id('C')), 'C adds expense to G1 via RPC');
select rls_test.must_fail(format($q$insert into public.group_members (group_id, user_id, status) values (%L, %L, 'accepted')$q$, rls_test.id('G1'), rls_test.id('C')), 'C adds self to G1');
select rls_test.must_fail(format($q$insert into public.group_members (group_id, user_id, status) values (%L, %L, 'pending')$q$, rls_test.id('G1'), rls_test.id('C')), 'C adds self to G1 as pending');
select rls_test.check(rls_test.n(format($q$update public.group_members set nickname = 'pwned' where user_id = %L$q$, rls_test.id('B'))) = 0, 'C edits B''s membership');
select rls_test.check(rls_test.n(format($q$delete from public.group_members where user_id = %L$q$, rls_test.id('B'))) = 0, 'C deletes B''s membership');
select rls_test.must_fail(format($q$update public.group_members set group_id = %L where user_id = %L$q$, rls_test.id('G1'), rls_test.id('C')), 'C moves own membership into G1');
select rls_test.must_fail(format($q$insert into public.notifications (user_id, sender_id, type, message) values (%L, %L, 'reminder', 'hi')$q$, rls_test.id('B'), rls_test.id('C')), 'C notifies B (no shared group)');
select rls_test.must_fail(format($q$insert into public.notifications (user_id, sender_id, type, message) values (%L, %L, 'reminder', 'hi')$q$, rls_test.id('B'), rls_test.id('A')), 'C sends a notification as A');
select rls_test.must_fail(format($q$update public.friends set status = 'accepted' where user_id = %L and friend_id = %L$q$, rls_test.id('C'), rls_test.id('A')), 'C self-accepts own outgoing request');
select rls_test.must_fail(format($q$insert into public.friends (user_id, friend_id, status) values (%L, %L, 'accepted')$q$, rls_test.id('C'), rls_test.id('B')), 'C inserts an accepted friendship with B');
select rls_test.must_fail(format($q$insert into public.friends (user_id, friend_id, status) values (%L, %L, 'pending')$q$, rls_test.id('B'), rls_test.id('C')), 'C forges a request from B');
select rls_test.check(rls_test.n(format($q$delete from public.friends where user_id = %L$q$, rls_test.id('B'))) = 0, 'C deletes B''s friendships');
select rls_test.must_fail(format($q$select public.get_or_create_direct_group(%L)$q$, rls_test.id('A')), 'C opens a direct group with A without being friends');
select rls_test.must_fail(format($q$insert into public.groups (name, created_by, is_direct) values ('d', %L, true)$q$, rls_test.id('C')), 'C creates a direct group directly');
select rls_test.must_fail(format($q$insert into public.groups (name, created_by) values ('x', %L)$q$, rls_test.id('A')), 'C creates a group owned by A');
select rls_test.check(rls_test.n(format($q$update public.groups set name = 'pwned' where id = %L$q$, rls_test.id('G1'))) = 0, 'C renames G1');
select rls_test.must_fail(format($q$select public.reset_group_invite(%L)$q$, rls_test.id('G1')), 'C resets the G1 invite');
select rls_test.must_fail(format($q$insert into public.recurring_expenses (group_id, paid_by, description, amount, splits, frequency, next_run) values (%L, %L, 'x', 1, '[]', 'weekly', current_date)$q$, rls_test.id('G2'), rls_test.id('C')), 'C inserts a recurring expense directly');

-- ───────────── D: pending invitee of G1 ─────────────
reset role;
select rls_test.act_as('D');

select rls_test.check(exists (select 1 from public.groups where id = rls_test.id('G1')), 'D (pending) sees the G1 name');
select rls_test.check((select count(*) from public.group_members where group_id = rls_test.id('G1')) = 1, 'D (pending) sees only own G1 row');
select rls_test.check(not exists (select 1 from public.expenses where group_id = rls_test.id('G1')), 'D (pending) cannot read G1 expenses');
-- legacy notifications tab: pending invites joined to the group name
select rls_test.check((select count(*) from public.group_members gm join public.groups g on g.id = gm.group_id
                       where gm.user_id = rls_test.id('D') and gm.status = 'pending' and g.name = 'G1') = 1,
                      'D lists the pending invite with its group name');
select rls_test.must_fail(format($q$update public.group_members set status = 'owner' where user_id = %L$q$, rls_test.id('D')), 'D sets a bogus status');
select rls_test.check(rls_test.n(format($q$update public.group_members set status = 'accepted' where group_id = %L and user_id = %L$q$, rls_test.id('G1'), rls_test.id('D'))) = 1, 'D accepts the G1 invite');
select rls_test.check(exists (select 1 from public.expenses where group_id = rls_test.id('G1')), 'D (accepted) reads G1 expenses');
select rls_test.check((select count(*) from public.group_members where group_id = rls_test.id('G1')) = 3, 'D (accepted) sees all G1 members');

-- ───────────── B: member of G1, not the owner ─────────────
reset role;
select rls_test.act_as('B');

select rls_test.check(rls_test.n(format($q$delete from public.group_members where group_id = %L and user_id = %L$q$, rls_test.id('G1'), rls_test.id('A'))) = 0, 'B removes owner A');
select rls_test.check(rls_test.n(format($q$update public.groups set name = 'pwned' where id = %L$q$, rls_test.id('G1'))) = 0, 'B renames G1');
select rls_test.must_fail(format($q$insert into public.group_members (group_id, user_id, status) values (%L, %L, 'pending')$q$, rls_test.id('G1'), rls_test.id('C')), 'B invites non-friend C');
select rls_test.must_fail(format($q$insert into public.group_members (group_id, user_id, status) values (%L, %L, 'accepted')$q$, rls_test.id('G1'), rls_test.id('F')), 'B adds someone as accepted');
-- legacy remind + settle-up notifications
select rls_test.check(rls_test.n(format($q$insert into public.notifications (user_id, sender_id, type, message) values (%L, %L, 'reminder', 'you owe me')$q$, rls_test.id('A'), rls_test.id('B'))) = 1, 'B reminds A');
select rls_test.check(rls_test.n(format($q$insert into public.notifications (user_id, sender_id, type, message) values (%L, %L, 'settlement', 'paid')$q$, rls_test.id('A'), rls_test.id('B'))) = 1, 'B sends A a settlement notice');
select rls_test.must_fail(format($q$insert into public.notifications (user_id, sender_id, type, message) values (%L, %L, 'expense', 'fake')$q$, rls_test.id('A'), rls_test.id('B')), 'B spoofs an expense notification');
select rls_test.must_fail(format($q$insert into public.notifications (user_id, sender_id, type, message) values (%L, %L, 'reminder', repeat('x', 501))$q$, rls_test.id('A'), rls_test.id('B')), 'B sends a 501-character message');
select rls_test.check(not exists (select 1 from public.notifications where user_id = rls_test.id('A')), 'B cannot read A''s notifications');
-- create_expense_with_splits: membership checks, split total, then a real save
select rls_test.must_fail(format($q$select public.create_expense_with_splits('{"group_id":"%s","paid_by":"%s","description":"x","amount":10,"currency":"USD"}'::jsonb, '[{"user_id":"%s","amount_owed":10}]'::jsonb)$q$, rls_test.id('G1'), rls_test.id('B'), rls_test.id('C')), 'B splits with non-member C');
select rls_test.must_fail(format($q$select public.create_expense_with_splits('{"group_id":"%s","paid_by":"%s","description":"x","amount":10,"currency":"USD"}'::jsonb, '[{"user_id":"%s","amount_owed":10}]'::jsonb)$q$, rls_test.id('G1'), rls_test.id('C'), rls_test.id('B')), 'B records non-member C as the payer');
select rls_test.must_fail(format($q$select public.create_expense_with_splits('{"group_id":"%s","paid_by":"%s","description":"x","amount":10,"currency":"USD"}'::jsonb, '[{"user_id":"%s","amount_owed":9}]'::jsonb)$q$, rls_test.id('G1'), rls_test.id('B'), rls_test.id('B')), 'B saves splits that don''t add up');
select rls_test.check((public.create_expense_with_splits(
    format('{"group_id":"%s","paid_by":"%s","description":"Lunch","amount":20,"currency":"USD","exchange_rate_to_usd":1,"category":"food"}', rls_test.id('G1'), rls_test.id('B'))::jsonb,
    format('[{"user_id":"%s","amount_owed":10},{"user_id":"%s","amount_owed":10}]', rls_test.id('A'), rls_test.id('B'))::jsonb,
    'weekly') ->> 'description') = 'Lunch', 'B adds a weekly expense via the RPC');
select rls_test.check((select count(*) from public.expenses where group_id = rls_test.id('G1')) = 2, 'B reads both G1 expenses');
select rls_test.check((select count(*) from public.expense_splits s join public.expenses e on e.id = s.expenses_id where e.group_id = rls_test.id('G1')) = 4, 'B reads all G1 splits');
select rls_test.check((select count(*) from public.recurring_expenses where group_id = rls_test.id('G1')) = 1, 'B reads the recurring expense');
select rls_test.check(rls_test.n(format($q$update public.recurring_expenses set amount = 999 where group_id = %L$q$, rls_test.id('G1'))) = 0, 'B edits a recurring expense directly');
select rls_test.check(public.get_or_create_direct_group(rls_test.id('A')) is not null, 'B opens a direct group with friend A');
savepoint b_leaves;
select rls_test.check(rls_test.n(format($q$delete from public.group_members where group_id = %L and user_id = %L$q$, rls_test.id('G1'), rls_test.id('B'))) = 1, 'B leaves G1');
select rls_test.check(not exists (select 1 from public.expenses where group_id = rls_test.id('G1')), 'B (left) no longer reads G1 expenses');
rollback to savepoint b_leaves;

reset role;
select rls_test.check((select count(*) from public.notifications where user_id = rls_test.id('A') and type = 'expense') = 1, 'the RPC notified A about the new expense');

-- ───────────── A: owner of G1 ─────────────
select rls_test.act_as('A');

select rls_test.check(rls_test.n(format($q$update public.groups set name = 'G1 renamed', description = 'd' where id = %L$q$, rls_test.id('G1'))) = 1, 'A renames G1');
select rls_test.must_fail(format($q$update public.groups set created_by = %L where id = %L$q$, rls_test.id('B'), rls_test.id('G1')), 'A hands ownership away directly');
select rls_test.must_fail(format($q$update public.groups set is_direct = true where id = %L$q$, rls_test.id('G1')), 'A flips is_direct');
select rls_test.check(length(public.reset_group_invite(rls_test.id('G1'))) = 10, 'A resets the G1 invite');
select rls_test.check((select count(*) from public.notifications where user_id = rls_test.id('A')) = 3, 'A reads own notifications');
-- legacy invite modal: invite an accepted friend as pending
select rls_test.check(rls_test.n(format($q$insert into public.group_members (group_id, user_id, status) values (%L, %L, 'pending')$q$, rls_test.id('G1'), rls_test.id('F'))) = 1, 'A invites friend F');
-- legacy accept-friend flow: accept the incoming row, then insert own reciprocal row
select rls_test.check(rls_test.n(format($q$update public.friends set status = 'accepted' where user_id = %L and friend_id = %L$q$, rls_test.id('C'), rls_test.id('A'))) = 1, 'A accepts C''s request');
select rls_test.check(rls_test.n(format($q$insert into public.friends (user_id, friend_id, status) values (%L, %L, 'accepted')$q$, rls_test.id('A'), rls_test.id('C'))) = 1, 'A inserts the reciprocal row');
-- legacy add-friend existence check sees both directions
select rls_test.check((select count(*) from public.friends
                       where (user_id = rls_test.id('A') and friend_id = rls_test.id('C'))
                          or (user_id = rls_test.id('C') and friend_id = rls_test.id('A'))) = 2, 'A sees both directions of A<->C');
-- legacy remove-friend: delete both directions
select rls_test.check(rls_test.n(format($q$delete from public.friends where user_id = %L and friend_id = %L$q$, rls_test.id('A'), rls_test.id('C'))) = 1, 'A deletes own row to C');
select rls_test.check(rls_test.n(format($q$delete from public.friends where user_id = %L and friend_id = %L$q$, rls_test.id('C'), rls_test.id('A'))) = 1, 'A deletes C''s row to A');
-- legacy create-group: insert + read back, then creator and friends in one batch
with g as (insert into public.groups (name, description, created_by) values ('New', null, rls_test.id('A')) returning id)
insert into rls_test.new_group select id from g;
select rls_test.check(exists (select 1 from public.groups where id = (select v from rls_test.new_group)), 'A reads back the new group');
select rls_test.check(rls_test.n(format($q$insert into public.group_members (group_id, user_id, status) values (%L, %L, 'accepted'), (%L, %L, 'pending'), (%L, %L, 'pending')$q$,
    (select v from rls_test.new_group), rls_test.id('A'),
    (select v from rls_test.new_group), rls_test.id('B'),
    (select v from rls_test.new_group), rls_test.id('F'))) = 3, 'A creates a group with friends B and F in one batch');
-- owner removes a member; any member stops a recurring expense; definer RPCs still work
select rls_test.check(rls_test.n(format($q$delete from public.group_members where group_id = %L and user_id = %L$q$, rls_test.id('G1'), rls_test.id('D'))) = 1, 'A removes D from G1');
select rls_test.check(rls_test.n(format($q$delete from public.recurring_expenses where group_id = %L$q$, rls_test.id('G1'))) = 1, 'A stops the recurring expense');
select rls_test.check(public.delete_expense(rls_test.exp_id('E1')) is null, 'A deletes E1 via the RPC');

-- ───────────── C joins G1 with the invite code (definer RPC) ─────────────
-- C can't read the code (G1 is invisible to C), so it's handed over out of band, like a shared link.
reset role;
create table rls_test.invite as select invite_code from public.groups where id = rls_test.id('G1');
grant select on rls_test.invite to authenticated;
select rls_test.act_as('C');
select rls_test.check(public.join_group_by_invite((select invite_code from rls_test.invite)) = rls_test.id('G1'), 'C joins G1 by invite code');
select rls_test.check(exists (select 1 from public.expenses where group_id = rls_test.id('G1')), 'C (joined) reads G1 expenses');

-- ───────────── Grants and leftovers ─────────────
reset role;
select rls_test.check(not has_function_privilege('anon', 'public._shares_group_with(uuid)', 'execute'), 'anon can call policy helpers');
select rls_test.check(not has_function_privilege('anon', 'public.create_expense_with_splits(jsonb, jsonb, text)', 'execute'), 'anon can call create_expense_with_splits');
select rls_test.check(not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename in ('groups', 'group_members', 'expenses', 'expense_splits', 'friends', 'notifications', 'recurring_expenses')
      and (qual = 'true' or with_check = 'true')),
  'a using(true) / with check(true) policy is still in place');

select 'ALL RLS TESTS PASSED' as result;

rollback;
