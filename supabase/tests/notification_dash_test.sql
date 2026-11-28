-- Tests for migrations/20261128140000_notification_dash_encoding.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261128140000_notification_dash_encoding.sql' \
--     supabase/tests/notification_dash_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1

begin;

-- >>> MIGRATION <<<

create schema nd_test;
create table nd_test.ids (k text primary key, v uuid);
insert into nd_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('G', gen_random_uuid());
create function nd_test.id(p text) returns uuid language sql stable as $$ select v from nd_test.ids where k = p $$;
create function nd_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'NOTIFICATION DASH TEST FAILED: %', what; end if; end $$;
grant usage on schema nd_test to authenticated;
grant select on all tables in schema nd_test to authenticated;
grant execute on all functions in schema nd_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-nd-' || substr(v::text, 1, 8) || '@example.invalid' from nd_test.ids where k <> 'G';
insert into public.profiles (id, full_name) select v, 'Nd ' || k from nd_test.ids where k <> 'G';
insert into public.groups (id, name, created_by) values (nd_test.id('G'), 'QA G', nd_test.id('A'));
insert into public.group_members (group_id, user_id, status)
  select nd_test.id('G'), v, 'accepted' from nd_test.ids where k in ('A', 'B');

-- A row written by the garbled version gets repaired by the migration's update (re-run it here).
insert into public.notifications (user_id, sender_id, type, message, group_id)
values (nd_test.id('B'), nd_test.id('A'), 'expense',
        'Nd A added "QA old" ' || chr(8218) || chr(196) || chr(238) || ' your share is 1.00 USD', nd_test.id('G'));
update public.notifications
set message = replace(message, chr(8218) || chr(196) || chr(238), chr(8212))
where position(chr(8218) || chr(196) || chr(238) in message) > 0;

select set_config('request.jwt.claims', json_build_object('sub', nd_test.id('A'), 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', nd_test.id('A')::text, true);
set local role authenticated;
select public.create_expense_with_splits(
  jsonb_build_object('group_id', nd_test.id('G'), 'paid_by', nd_test.id('A'), 'description', 'QA Pizza',
                     'amount', 10, 'currency', 'USD', 'exchange_rate_to_usd', 1),
  jsonb_build_array(jsonb_build_object('user_id', nd_test.id('B'), 'amount_owed', 5),
                    jsonb_build_object('user_id', nd_test.id('A'), 'amount_owed', 5)));
select public.create_expense_with_splits(
  jsonb_build_object('group_id', nd_test.id('G'), 'paid_by', nd_test.id('A'), 'description', 'QA Ramen',
                     'amount', 1001, 'currency', 'JPY', 'exchange_rate_to_usd', 0.0064),
  jsonb_build_array(jsonb_build_object('user_id', nd_test.id('B'), 'amount_owed', 500),
                    jsonb_build_object('user_id', nd_test.id('A'), 'amount_owed', 501)));
reset role;

select nd_test.check((select count(*) from public.notifications where user_id = nd_test.id('B')) = 3, 'three notifications for B');
select nd_test.check((select message from public.notifications where user_id = nd_test.id('B') and message like '%QA Pizza%')
  = 'Nd A added "QA Pizza" ' || chr(8212) || ' your share is 5.00 USD', 'USD text uses a real em dash');
select nd_test.check((select message from public.notifications where user_id = nd_test.id('B') and message like '%QA Ramen%')
  = 'Nd A added "QA Ramen" ' || chr(8212) || ' your share is 500 JPY', 'JPY text: em dash, whole yen');
select nd_test.check((select message from public.notifications where user_id = nd_test.id('B') and message like '%QA old%')
  = 'Nd A added "QA old" ' || chr(8212) || ' your share is 1.00 USD', 'garbled row repaired');
select nd_test.check(not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace
  and position(chr(8218) || chr(196) || chr(238) in prosrc) > 0), 'no function holds the garbled sequence');
select nd_test.check((select prosecdef from pg_proc where proname = 'create_expense_with_splits'
  and pronamespace = 'public'::regnamespace), 'still security definer');

select 'ALL NOTIFICATION DASH TESTS PASSED' as result;
rollback;
