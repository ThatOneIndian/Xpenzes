-- Tests for migrations/20261126140000_delete_group_own_receipts_only.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261126140000_delete_group_own_receipts_only.sql' \
--     supabase/tests/delete_group_own_receipts_only_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Cast: A owns GA (the attacker's group); V owns GV, which has a real receipt photo. A adds an
-- expense in GA whose receipt_path points at V's photo, then deletes GA.

begin;

-- >>> MIGRATION <<<

create schema dg_test;
create table dg_test.ids (k text primary key, v uuid);
insert into dg_test.ids values ('A', gen_random_uuid()), ('V', gen_random_uuid()),
  ('GA', gen_random_uuid()), ('GV', gen_random_uuid()), ('RA', gen_random_uuid()), ('RV', gen_random_uuid());
create function dg_test.id(p text) returns uuid language sql stable as $$ select v from dg_test.ids where k = p $$;
create function dg_test.path(g text, r text) returns text language sql stable as $$ select dg_test.id(g)::text || '/' || dg_test.id(r)::text || '.jpg' $$;
create function dg_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', dg_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', dg_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function dg_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'DELETE GROUP RECEIPTS TEST FAILED: %', what; end if; end $$;
create function dg_test.visible(p text) returns bigint language sql stable as $$
  select count(*) from storage.objects where bucket_id = 'receipts' and name = p $$;
grant usage on schema dg_test to authenticated;
grant select on all tables in schema dg_test to authenticated;
grant execute on all functions in schema dg_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-dg-' || substr(v::text, 1, 8) || '@example.invalid' from dg_test.ids where k in ('A', 'V');
insert into public.profiles (id, full_name) select v, 'Dg ' || k from dg_test.ids where k in ('A', 'V');
insert into public.groups (id, name, created_by) values
  (dg_test.id('GA'), 'QA attacker', dg_test.id('A')), (dg_test.id('GV'), 'QA victim', dg_test.id('V'));
insert into public.group_members (group_id, user_id, status) values
  (dg_test.id('GA'), dg_test.id('A'), 'accepted'), (dg_test.id('GV'), dg_test.id('V'), 'accepted');
-- V's real photo, and A's own photo.
insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd, receipt_path) values
  (dg_test.id('GV'), dg_test.id('V'), 'QA real', 10, 'USD', 1, dg_test.path('GV', 'RV'));
insert into storage.objects (bucket_id, name, owner) values
  ('receipts', dg_test.path('GV', 'RV'), dg_test.id('V')), ('receipts', dg_test.path('GA', 'RA'), dg_test.id('A'));

-- A points an expense in GA at V's photo (the RPC doesn't check the path), plus one own photo.
select dg_test.act_as('A');
select public.create_expense_with_splits(
  jsonb_build_object('group_id', dg_test.id('GA'), 'paid_by', dg_test.id('A'), 'description', 'QA steal', 'amount', 10,
                     'currency', 'USD', 'exchange_rate_to_usd', 1, 'category', 'general', 'receipt_path', dg_test.path('GV', 'RV')),
  jsonb_build_array(jsonb_build_object('user_id', dg_test.id('A'), 'amount_owed', 10)));
select public.create_expense_with_splits(
  jsonb_build_object('group_id', dg_test.id('GA'), 'paid_by', dg_test.id('A'), 'description', 'QA own', 'amount', 5,
                     'currency', 'USD', 'exchange_rate_to_usd', 1, 'category', 'general', 'receipt_path', dg_test.path('GA', 'RA')),
  jsonb_build_array(jsonb_build_object('user_id', dg_test.id('A'), 'amount_owed', 5)));
select dg_test.check(dg_test.visible(dg_test.path('GV', 'RV')) = 0, 'A cannot see V''s photo before');

select dg_test.check(public.delete_group(dg_test.id('GA')) = array[dg_test.path('GA', 'RA')], 'only own-folder path returned');
select dg_test.check(not public._may_delete_receipt(dg_test.path('GV', 'RV')), 'V''s photo not recorded for A');
select dg_test.check(dg_test.visible(dg_test.path('GV', 'RV')) = 0, 'A still cannot see V''s photo');
select dg_test.check(public._may_delete_receipt(dg_test.path('GA', 'RA')), 'A''s own photo still deletable');
select dg_test.check(dg_test.visible(dg_test.path('GA', 'RA')) = 1, 'A sees own photo after delete');
reset role;

select dg_test.check((select count(*) from public.receipt_deletions where path = dg_test.path('GV', 'RV')) = 0, 'no row for victim path');

select 'ALL DELETE GROUP RECEIPTS TESTS PASSED' as result;
rollback;
