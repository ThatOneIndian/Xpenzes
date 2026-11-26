-- Tests for migrations/20261126130000_receipt_read_after_group_delete.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261126130000_receipt_read_after_group_delete.sql' \
--     supabase/tests/receipt_read_after_group_delete_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1
--
-- Needs 20261126120000 already applied. Cast: A owns G1 with B; G1 has an expense with a receipt.
-- Storage deletes rows with a WHERE on the name, so the row must be visible (SELECT) as well as
-- deletable (DELETE) for the caller: both are checked here as the authenticated role.

begin;

-- >>> MIGRATION <<<

create schema rr_test;
create table rr_test.ids (k text primary key, v uuid);
insert into rr_test.ids values ('A', gen_random_uuid()), ('B', gen_random_uuid()), ('G1', gen_random_uuid()), ('R1', gen_random_uuid());
create function rr_test.id(p text) returns uuid language sql stable as $$ select v from rr_test.ids where k = p $$;
create function rr_test.path() returns text language sql stable as $$ select rr_test.id('G1')::text || '/' || rr_test.id('R1')::text || '.jpg' $$;
create function rr_test.act_as(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', rr_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', rr_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function rr_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'RECEIPT READ TEST FAILED: %', what; end if; end $$;
grant usage on schema rr_test to authenticated;
grant select on all tables in schema rr_test to authenticated;
grant execute on all functions in schema rr_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-rr-' || substr(v::text, 1, 8) || '@example.invalid' from rr_test.ids where k in ('A', 'B');
insert into public.profiles (id, full_name) select v, 'Rr ' || k from rr_test.ids where k in ('A', 'B');
insert into public.groups (id, name, created_by) values (rr_test.id('G1'), 'QA G1', rr_test.id('A'));
insert into public.group_members (group_id, user_id, status) values
  (rr_test.id('G1'), rr_test.id('A'), 'accepted'), (rr_test.id('G1'), rr_test.id('B'), 'accepted');
insert into public.expenses (group_id, paid_by, description, amount, currency, exchange_rate_to_usd, receipt_path)
  values (rr_test.id('G1'), rr_test.id('A'), 'QA', 10, 'USD', 1, rr_test.path());
-- The photo's Storage row (the file itself isn't needed for the policy checks).
insert into storage.objects (bucket_id, name, owner) values ('receipts', rr_test.path(), rr_test.id('A'));

-- While a member: visible to both.
select rr_test.act_as('B');
select rr_test.check((select count(*) from storage.objects where bucket_id = 'receipts' and name = rr_test.path()) = 1, 'member sees photo');
reset role;

-- The owner deletes the group: memberships are gone, but the owner can still see the photo.
select rr_test.act_as('A');
select rr_test.check(public.delete_group(rr_test.id('G1')) = array[rr_test.path()], 'paths returned');
select rr_test.check((select count(*) from storage.objects where bucket_id = 'receipts' and name = rr_test.path()) = 1,
  'owner still sees the photo after delete_group');
reset role;

-- B, no longer a member and not the deleter: can't see it.
select rr_test.act_as('B');
select rr_test.check((select count(*) from storage.objects where bucket_id = 'receipts' and name = rr_test.path()) = 0,
  'former member cannot see it');
reset role;

-- The owner's delete (what the Storage API runs) now matches the row. Storage may forbid direct
-- table deletes; if so, visibility + the DELETE policy above are what the API relies on.
select rr_test.act_as('A');
do $$
declare n int;
begin
  begin
    delete from storage.objects where bucket_id = 'receipts' and name = rr_test.path();
    get diagnostics n = row_count;
    perform rr_test.check(n = 1, 'owner delete matched the row');
  exception when others then
    if sqlerrm not ilike '%storage%' and sqlerrm not ilike '%direct%' then raise; end if;
    raise notice 'direct delete blocked by Storage (%); visibility already checked', sqlerrm;
  end;
end $$;
reset role;

select 'ALL RECEIPT READ TESTS PASSED' as result;
rollback;
