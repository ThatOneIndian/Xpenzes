-- Tests for migrations/20261117160000_reminder_limit.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261117160000_reminder_limit.sql' \
--     supabase/tests/reminder_limit_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Needs the tightened RLS (20261117090000) already applied.
-- Cast: A and B share groups G1 and G2. C shares nothing with them.

begin;

-- >>> MIGRATION <<<

create schema rem_test;
create table rem_test.ids (k text primary key, v uuid);
insert into rem_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('C', gen_random_uuid()),
  ('G1', gen_random_uuid()), ('G2', gen_random_uuid()), ('G3', gen_random_uuid());
create function rem_test.id(p text) returns uuid language sql stable as $$ select v from rem_test.ids where k = p $$;
create function rem_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', rem_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', rem_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function rem_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'REMINDER TEST FAILED: %', what; end if; end $$;
-- Expect a rejection: RLS (42501) or the limit trigger (P0001); anything else re-raises.
create function rem_test.must_fail(p_sql text, what text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when insufficient_privilege then return 'rls';
            when raise_exception then return sqlerrm;
  end;
  raise exception 'REMINDER TEST FAILED (expected rejection): %', what;
end $$;
create function rem_test.remind(p_from text, p_to text, p_group text) returns void language plpgsql as $$
begin
  execute format('insert into public.notifications (user_id, sender_id, type, message, group_id) values (%L, %L, %L, %L, %L)',
    rem_test.id(p_to), rem_test.id(p_from), 'reminder', 'you owe me', case when p_group is null then null else rem_test.id(p_group) end);
end $$;
grant usage on schema rem_test to authenticated;
grant select on all tables in schema rem_test to authenticated;
grant execute on all functions in schema rem_test to authenticated;

insert into auth.users (id, email) select v, lower(k) || '-rem-' || substr(v::text, 1, 8) || '@example.invalid' from rem_test.ids where k in ('A', 'B', 'C');
insert into public.profiles (id, full_name) select v, 'Rem ' || k from rem_test.ids where k in ('A', 'B', 'C');
insert into public.groups (id, name, created_by) select v, k, rem_test.id('A') from rem_test.ids where k in ('G1', 'G2', 'G3');
insert into public.group_members (group_id, user_id, status) values
  (rem_test.id('G1'), rem_test.id('A'), 'accepted'), (rem_test.id('G1'), rem_test.id('B'), 'accepted'),
  (rem_test.id('G2'), rem_test.id('A'), 'accepted'), (rem_test.id('G2'), rem_test.id('B'), 'accepted'),
  (rem_test.id('G3'), rem_test.id('A'), 'accepted'), (rem_test.id('G3'), rem_test.id('C'), 'accepted');

select rem_test.act_as('A');
select rem_test.check(public.reminder_available_at(rem_test.id('G1'), rem_test.id('B')) is null, 'first reminder available now');
select rem_test.remind('A', 'B', 'G1');
select rem_test.check(public.reminder_available_at(rem_test.id('G1'), rem_test.id('B')) > now() + interval '23 hours',
  'next reminder about 24h away');
select rem_test.check(rem_test.must_fail($$select rem_test.remind('A', 'B', 'G1')$$, 'second reminder same group')
  = 'You already sent a reminder in the last 24 hours.', 'limit message');
-- Another group is a separate allowance.
select rem_test.remind('A', 'B', 'G2');
-- Settlement notices aren't limited.
insert into public.notifications (user_id, sender_id, type, message, group_id)
values (rem_test.id('B'), rem_test.id('A'), 'settlement', 'paid', rem_test.id('G1'));
insert into public.notifications (user_id, sender_id, type, message, group_id)
values (rem_test.id('B'), rem_test.id('A'), 'settlement', 'paid again', rem_test.id('G1'));
-- Legacy clients send no group: limited per sender + recipient.
select rem_test.remind('A', 'B', null);
select rem_test.check(rem_test.must_fail($$select rem_test.remind('A', 'B', null)$$, 'legacy second reminder') like 'You already sent%', 'legacy limit');
-- group_id must be a group both people are in (A and B share no G3).
select rem_test.check(rem_test.must_fail($$select rem_test.remind('A', 'B', 'G3')$$, 'reminder tagged with a group B is not in') = 'rls', 'group check');
-- B reminding A is its own allowance.
reset role;
select rem_test.act_as('B');
select rem_test.remind('B', 'A', 'G1');

-- After 24 hours it's allowed again: age the earlier reminder and retry.
reset role;
update public.notifications set created_at = now() - interval '25 hours'
where sender_id = rem_test.id('A') and user_id = rem_test.id('B') and group_id = rem_test.id('G1') and type = 'reminder';
select rem_test.act_as('A');
select rem_test.check(public.reminder_available_at(rem_test.id('G1'), rem_test.id('B')) is null, 'available again after 24h');
select rem_test.remind('A', 'B', 'G1');

reset role;
select rem_test.check(not has_function_privilege('anon', 'public.reminder_available_at(uuid, uuid)', 'execute'), 'anon cannot call');
select rem_test.check(not has_function_privilege('authenticated', 'public._last_reminder_at(uuid, uuid, uuid)', 'execute'), 'helper not callable');

select 'ALL REMINDER TESTS PASSED' as result;
rollback;
