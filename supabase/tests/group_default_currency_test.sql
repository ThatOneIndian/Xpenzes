-- Tests for migrations/20261215140000_group_default_currency.sql. One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh \
--     supabase/tests/group_default_currency_test.sql:supabase/migrations/20261215140000_group_default_currency.sql

begin;

-- >>> MIGRATION <<<

create schema gdc_test;
create table gdc_test.ids (k text primary key, v uuid);
insert into gdc_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'X', 'g_old', 'g_main']) k;
create function gdc_test.id(p text) returns uuid language sql stable as $$ select v from gdc_test.ids where k = p $$;
create function gdc_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'GROUP DEFAULT CURRENCY TEST FAILED: %', what; end if; end $$;
-- Runs a statement as the current role; returns null on success, else the SQLSTATE.
create function gdc_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate; end $$;
create function gdc_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
create function gdc_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', gdc_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', gdc_test.id(p)::text, true);
  set local role authenticated;
end $$;
grant usage on schema gdc_test to authenticated, anon;
grant select on all tables in schema gdc_test to authenticated, anon;
grant execute on all functions in schema gdc_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-gdc-' || substr(v::text, 1, 8) || '@example.invalid' from gdc_test.ids where k not like 'g\_%';
insert into public.profiles (id, full_name, username)
  select v, 'Gdc ' || k, 'gdc_' || lower(k) || '_' || substr(v::text, 1, 6) from gdc_test.ids where k not like 'g\_%';

-- A group inserted without the column (an existing group, or one an older app creates) is USD.
insert into public.groups (id, name, created_by) values (gdc_test.id('g_old'), 'Old', gdc_test.id('A'));
select gdc_test.check((select default_currency from public.groups where id = gdc_test.id('g_old')) = 'USD',
                      'groups without a default start in USD');

-- The CHECK: only the supported upper-case codes.
select gdc_test.check(gdc_test.fails($q$update public.groups set default_currency = 'CAD' where name = 'Old'$q$) = '23514',
                      'unsupported currency rejected');
select gdc_test.check(gdc_test.fails($q$update public.groups set default_currency = 'jpy' where name = 'Old'$q$) = '23514',
                      'lower-case code rejected');
select gdc_test.check(gdc_test.fails($q$update public.groups set default_currency = null where name = 'Old'$q$) = '23502',
                      'null rejected');

-- The creator sets it when creating the group (insert as authenticated, through RLS).
select gdc_test.act('A');
select gdc_test.check(gdc_test.fails(format(
  $q$insert into public.groups (id, name, created_by, default_currency) values (%L, 'Tokyo trip', %L, 'JPY')$q$,
  gdc_test.id('g_main'), gdc_test.id('A'))) is null, 'creator creates a JPY group');
insert into public.group_members (group_id, user_id, status) values (gdc_test.id('g_main'), gdc_test.id('A'), 'accepted');
reset role;
insert into public.group_members (group_id, user_id, status) values (gdc_test.id('g_main'), gdc_test.id('B'), 'accepted');
select gdc_test.check((select default_currency from public.groups where id = gdc_test.id('g_main')) = 'JPY',
                      'JPY saved on create');

-- Members read it.
select gdc_test.act('B');
select gdc_test.check((select default_currency from public.groups where id = gdc_test.id('g_main')) = 'JPY',
                      'a member reads the default');
-- A member who isn't the owner can't change it (RLS: no rows updated).
select gdc_test.check(gdc_test.rows(format(
  $q$update public.groups set default_currency = 'EUR' where id = %L$q$, gdc_test.id('g_main'))) = 0,
  'non-owner update changes nothing');
reset role;

-- An outsider can't read it.
select gdc_test.act('X');
select gdc_test.check(not exists (select 1 from public.groups where id = gdc_test.id('g_main')), 'outsider sees no group');
reset role;

-- The owner changes it (column grant), together with name and description.
select gdc_test.act('A');
select gdc_test.check(gdc_test.rows(format(
  $q$update public.groups set name = 'Tokyo', description = null, default_currency = 'TWD' where id = %L$q$,
  gdc_test.id('g_main'))) = 1, 'owner updates the default');
-- Other columns stay locked.
select gdc_test.check(gdc_test.fails(format(
  $q$update public.groups set is_direct = true where id = %L$q$, gdc_test.id('g_main'))) = '42501',
  'is_direct still not updatable');
select gdc_test.check(gdc_test.fails(format(
  $q$update public.groups set created_by = %L where id = %L$q$, gdc_test.id('B'), gdc_test.id('g_main'))) = '42501',
  'created_by still not updatable');
reset role;
select gdc_test.check((select default_currency from public.groups where id = gdc_test.id('g_main')) = 'TWD',
                      'TWD saved');

-- anon can't update it.
set local role anon;
select gdc_test.check(gdc_test.fails(format(
  $q$update public.groups set default_currency = 'GBP' where id = %L$q$, gdc_test.id('g_main'))) = '42501',
  'anon cannot update');
reset role;

-- Re-applying the migration is harmless and keeps the value.
-- >>> MIGRATION <<<
select gdc_test.check((select default_currency from public.groups where id = gdc_test.id('g_main')) = 'TWD',
                      'value kept after re-apply');

select 'group default currency tests passed';
rollback;
