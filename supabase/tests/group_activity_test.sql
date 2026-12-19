-- Tests for migrations/20261215180000_group_activity.sql (specs/activity-log.md).
-- One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh \
--     supabase/tests/group_activity_test.sql:supabase/migrations/20261215180000_group_activity.sql
--
-- Cast: A owns G; B and C are members; X is in no group. Two expenses exist before the
-- migration (direct inserts, so nothing logs them): they are backfilled.

begin;

create schema ga_test;
create table ga_test.ids (k text primary key, v uuid);
insert into ga_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'C', 'X', 'G']) k;
create table ga_test.saved (k text primary key, id bigint);
create function ga_test.id(p text) returns uuid language sql stable as $$ select v from ga_test.ids where k = p $$;
create function ga_test.eid(p text) returns bigint language sql stable as $$ select id from ga_test.saved where k = p $$;
create function ga_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', ga_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', ga_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function ga_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'GROUP ACTIVITY TEST FAILED: %', what; end if; end $$;
create function ga_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlerrm; end $$;
create function ga_test.split1(p text, a numeric) returns jsonb language sql stable as $$
  select jsonb_build_array(jsonb_build_object('user_id', ga_test.id(p), 'amount_owed', a::text)) $$;
create function ga_test.split3(a numeric, b numeric, c numeric) returns jsonb language sql stable as $$
  select jsonb_build_array(jsonb_build_object('user_id', ga_test.id('A'), 'amount_owed', a::text),
                           jsonb_build_object('user_id', ga_test.id('B'), 'amount_owed', b::text),
                           jsonb_build_object('user_id', ga_test.id('C'), 'amount_owed', c::text)) $$;
create function ga_test.expense(p_desc text, p_amount numeric, p_currency text, p_payer text,
                                p_category text default 'general', p_pending boolean default false) returns jsonb
language sql stable as $$
  select jsonb_build_object('group_id', ga_test.id('G'), 'paid_by', ga_test.id(p_payer), 'description', p_desc,
                            'amount', p_amount::text, 'currency', p_currency,
                            'exchange_rate_to_usd', case p_currency when 'JPY' then '0.0065' else '1' end,
                            'category', p_category, 'is_pending', p_pending) $$;
create function ga_test.add(p_key text, p_expense jsonb, p_splits jsonb) returns void language plpgsql as $$
begin
  insert into ga_test.saved select p_key, (public.create_expense_with_splits(p_expense, p_splits) ->> 'id')::bigint;
end $$;
grant usage on schema ga_test to authenticated, anon;
grant select, insert on all tables in schema ga_test to authenticated;
grant execute on all functions in schema ga_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-ga-' || substr(v::text, 1, 8) || '@example.invalid' from ga_test.ids where k <> 'G';
insert into public.profiles (id, full_name) select v, 'Ga ' || k from ga_test.ids where k <> 'G';
insert into public.groups (id, name, created_by) values (ga_test.id('G'), 'Flat', ga_test.id('A'));
insert into public.group_members (group_id, user_id, status)
  select ga_test.id('G'), v, 'accepted' from ga_test.ids where k in ('A', 'B', 'C');

-- Before the migration: an old expense by B and a legacy settlement C -> A (no category).
with e as (
  insert into public.expenses (group_id, paid_by, created_by, description, amount, currency, category, created_at)
  values (ga_test.id('G'), ga_test.id('B'), ga_test.id('B'), 'Old rent', 900, 'USD', 'general', now() - interval '3 days')
  returning id)
insert into ga_test.saved select 'old', id from e;
insert into public.expense_splits (expenses_id, user_id, amount_owed)
  select ga_test.eid('old'), v, 300 from ga_test.ids where k in ('A', 'B', 'C');
with e as (
  insert into public.expenses (group_id, paid_by, created_by, description, amount, currency, category, created_at)
  values (ga_test.id('G'), ga_test.id('C'), ga_test.id('C'), chr(128184) || ' Settle up', 50, 'USD', 'general',
          now() - interval '2 days')
  returning id)
insert into ga_test.saved select 'oldpay', id from e;
insert into public.expense_splits (expenses_id, user_id, amount_owed) values (ga_test.eid('oldpay'), ga_test.id('A'), 50);
-- The snapshot may already hold the table (schema.sql is updated with the migration): start empty.
do $$ begin
  if to_regclass('public.group_activity') is not null then execute 'delete from public.group_activity'; end if;
end $$;

-- >>> MIGRATION <<<

-- The newest entry for an expense.
create function ga_test.last(p_key text) returns public.group_activity language sql stable as $$
  select * from public.group_activity where expense_id = ga_test.eid(p_key) order by id desc limit 1 $$;
create function ga_test.count(p_key text) returns bigint language sql stable as $$
  select count(*) from public.group_activity where expense_id = ga_test.eid(p_key) $$;
grant execute on all functions in schema ga_test to authenticated, anon;

-- ---------------------------------------------------------------- backfill
select ga_test.check(ga_test.count('old') = 1 and (ga_test.last('old')).action = 'added'
                     and (ga_test.last('old')).actor_id = ga_test.id('B') and (ga_test.last('old')).amount = 900
                     and not (ga_test.last('old')).is_settlement, 'old expense backfilled');
select ga_test.check((ga_test.last('oldpay')).is_settlement and (ga_test.last('oldpay')).recipient_id = ga_test.id('A')
                     and (ga_test.last('oldpay')).payer_id = ga_test.id('C'), 'legacy settlement backfilled with recipient');
select ga_test.check((select array_agg(expense_id order by id) from public.group_activity)
                     = array[ga_test.eid('old'), ga_test.eid('oldpay')], 'backfill in time order');

-- ---------------------------------------------------------------- add
select ga_test.act('A');
select ga_test.add('dinner', ga_test.expense('Dinner', 60, 'USD', 'A'), ga_test.split3(20, 20, 20));
select ga_test.check((ga_test.last('dinner')).action = 'added' and (ga_test.last('dinner')).actor_id = ga_test.id('A')
                     and (ga_test.last('dinner')).amount = 60 and (ga_test.last('dinner')).currency = 'USD'
                     and (ga_test.last('dinner')).description = 'Dinner' and not (ga_test.last('dinner')).is_pending
                     and (ga_test.last('dinner')).recipient_id is null, 'added');

-- ---------------------------------------------------------------- edit
-- Saved unchanged: no entry.
select public.update_expense_with_splits(ga_test.eid('dinner'), ga_test.expense('Dinner', 60, 'USD', 'A'), ga_test.split3(20, 20, 20));
select ga_test.check(ga_test.count('dinner') = 1, 'unchanged edit not logged');
-- Amount + name (the split changes with the amount).
select public.update_expense_with_splits(ga_test.eid('dinner'), ga_test.expense('Team dinner', 80, 'USD', 'A'),
                                         ga_test.split3(26.66, 26.67, 26.67));
select ga_test.check((ga_test.last('dinner')).action = 'edited'
                     and (ga_test.last('dinner')).changes = array['amount', 'description', 'split']
                     and (ga_test.last('dinner')).old_amount = 60 and (ga_test.last('dinner')).old_currency = 'USD'
                     and (ga_test.last('dinner')).amount = 80 and (ga_test.last('dinner')).old_description = 'Dinner'
                     and (ga_test.last('dinner')).description = 'Team dinner', 'edited amount + name');
-- Only the split; same numbers written differently ("26.660") are no change.
select public.update_expense_with_splits(ga_test.eid('dinner'), ga_test.expense('Team dinner', 80, 'USD', 'A'),
                                         ga_test.split3(26.660, 26.67, 26.67));
select ga_test.check(ga_test.count('dinner') = 2, '26.660 = 26.66: no entry');
select public.update_expense_with_splits(ga_test.eid('dinner'), ga_test.expense('Team dinner', 80, 'USD', 'B'),
                                         ga_test.split3(40, 40, 0));
select ga_test.check((ga_test.last('dinner')).changes = array['payer', 'split']
                     and (ga_test.last('dinner')).old_amount is null and (ga_test.last('dinner')).old_description is null,
                     'edited payer + split only');
-- B (now the payer) edits the category.
reset role;
select ga_test.act('B');
select public.update_expense_with_splits(ga_test.eid('dinner'), ga_test.expense('Team dinner', 80, 'USD', 'B', 'food'),
                                         ga_test.split3(40, 40, 0));
select ga_test.check((ga_test.last('dinner')).changes = array['category'] and (ga_test.last('dinner')).actor_id = ga_test.id('B'),
                     'edited category, by B');

-- ---------------------------------------------------------------- settlement
select ga_test.add('pay', ga_test.expense('Settle up', 40, 'USD', 'B', 'settlement'), ga_test.split1('A', 40));
select ga_test.check((ga_test.last('pay')).is_settlement and (ga_test.last('pay')).payer_id = ga_test.id('B')
                     and (ga_test.last('pay')).recipient_id = ga_test.id('A') and (ga_test.last('pay')).actor_id = ga_test.id('B'),
                     'settlement added with payer and recipient');
select public.delete_expense(ga_test.eid('pay'));
select ga_test.check((ga_test.last('pay')).action = 'deleted' and (ga_test.last('pay')).is_settlement
                     and (ga_test.last('pay')).recipient_id = ga_test.id('A') and (ga_test.last('pay')).amount = 40,
                     'settlement deleted keeps payer and recipient');
reset role;

-- ---------------------------------------------------------------- delete
select ga_test.act('A');
select public.delete_expense(ga_test.eid('dinner'));
select ga_test.check((ga_test.last('dinner')).action = 'deleted' and (ga_test.last('dinner')).description = 'Team dinner'
                     and (ga_test.last('dinner')).amount = 80 and (ga_test.last('dinner')).actor_id = ga_test.id('A'),
                     'deleted');
select ga_test.check(ga_test.count('dinner') = 5, 'history kept after delete');

-- ---------------------------------------------------------------- pending + finalize
select ga_test.add('car', ga_test.expense('Car rental', 12000, 'JPY', 'A', 'general', true), ga_test.split3(4000, 4000, 4000));
select ga_test.check((ga_test.last('car')).is_pending and (ga_test.last('car')).currency = 'JPY', 'pending added');
select public.finalize_expense(ga_test.eid('car'), jsonb_build_object('amount', '13201', 'exchange_rate_to_usd', '0.0066'),
                               ga_test.split3(4401, 4400, 4400));
select ga_test.check((ga_test.last('car')).action = 'finalized' and (ga_test.last('car')).amount = 13201
                     and (ga_test.last('car')).old_amount = 12000 and (ga_test.last('car')).old_currency = 'JPY'
                     and not (ga_test.last('car')).is_pending and (ga_test.last('car')).changes = '{}',
                     'finalized with the quote');

-- ---------------------------------------------------------------- reading
select ga_test.check((select count(*) from public.group_activity) = 11, 'A reads every entry of G');
select ga_test.check(ga_test.fails($q$insert into public.group_activity (group_id, action, amount, currency)
                                      values (ga_test.id('G'), 'added', 1, 'USD')$q$) is not null, 'members can''t insert');
select ga_test.check(ga_test.fails($q$update public.group_activity set description = 'x'$q$) is not null, 'members can''t update');
select ga_test.check(ga_test.fails($q$delete from public.group_activity$q$) is not null, 'members can''t delete');
select ga_test.check(ga_test.fails($q$select public._log_expense_activity('added', null::public.expenses, null)$q$) is not null,
                     'writer not callable');
reset role;
select ga_test.act('X');
select ga_test.check((select count(*) from public.group_activity) = 0, 'outsider reads nothing');
reset role;
set local role anon;
select ga_test.check(ga_test.fails($q$select 1 from public.group_activity$q$) is not null, 'anon has no access');
reset role;

-- ---------------------------------------------------------------- recurring
insert into public.recurring_expenses (group_id, created_by, paid_by, description, amount, currency, splits, frequency, next_run)
values (ga_test.id('G'), ga_test.id('A'), ga_test.id('A'), 'Internet', 30, 'USD', ga_test.split3(10, 10, 10), 'monthly', current_date);
select public.process_recurring_expenses();
select ga_test.check((select count(*) from public.group_activity
                      where description = 'Internet' and action = 'added' and actor_id is null and is_recurring
                        and payer_id = ga_test.id('A') and amount = 30) = 1, 'recurring run logged without actor');

-- ---------------------------------------------------------------- logging never blocks
-- Break the table for a moment: the expense still saves.
alter table public.group_activity add constraint ga_test_break check (false) not valid;
select ga_test.act('A');
select ga_test.add('still', ga_test.expense('Still saved', 5, 'USD', 'A'), ga_test.split3(5, 0, 0));
reset role;
select ga_test.check(ga_test.eid('still') is not null and ga_test.count('still') = 0, 'a log failure doesn''t block the expense');
alter table public.group_activity drop constraint ga_test_break;

-- ---------------------------------------------------------------- group delete
delete from public.groups where id = ga_test.id('G');
select ga_test.check((select count(*) from public.group_activity where group_id = ga_test.id('G')) = 0, 'cascade with the group');

select 'ALL GROUP ACTIVITY TESTS PASSED';
rollback;
