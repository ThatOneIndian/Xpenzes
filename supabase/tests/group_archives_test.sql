-- Tests for migrations/20261222114500_group_archives.sql. One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh \
--     supabase/tests/group_archives_test.sql:supabase/migrations/20261222114500_group_archives.sql

begin;

-- >>> MIGRATION <<<

create schema ga_test;
create table ga_test.ids (k text primary key, v uuid);
insert into ga_test.ids select k, gen_random_uuid()
  from unnest(array['A', 'B', 'P', 'X', 'g_trip', 'g_flat', 'g_direct']) k;
create function ga_test.id(p text) returns uuid language sql stable as $$ select v from ga_test.ids where k = p $$;
create function ga_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'GROUP ARCHIVES TEST FAILED: %', what; end if; end $$;
-- Runs a statement as the current role; returns null on success, else the SQLSTATE.
create function ga_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate; end $$;
create function ga_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
create function ga_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', ga_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', ga_test.id(p)::text, true);
  set local role authenticated;
end $$;
-- What the apps send: an insert that ignores an existing row.
create function ga_test.archive(g text) returns text language sql as $$
  select ga_test.fails(format('insert into public.group_archives (group_id) values (%L) on conflict (group_id, user_id) do nothing',
                              ga_test.id(g))) $$;
grant usage on schema ga_test to authenticated, anon;
grant select on all tables in schema ga_test to authenticated, anon;
grant execute on all functions in schema ga_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-ga-' || substr(v::text, 1, 8) || '@example.invalid' from ga_test.ids where k not like 'g\_%';
insert into public.profiles (id, full_name, username)
  select v, 'Ga ' || k, 'ga_' || lower(k) || '_' || substr(v::text, 1, 6) from ga_test.ids where k not like 'g\_%';
insert into public.groups (id, name, created_by, is_direct) values
  (ga_test.id('g_trip'), 'Tokyo trip', ga_test.id('A'), false),
  (ga_test.id('g_flat'), 'Flat', ga_test.id('B'), false),
  (ga_test.id('g_direct'), null, ga_test.id('A'), true);
insert into public.group_members (group_id, user_id, status) values
  (ga_test.id('g_trip'), ga_test.id('A'), 'accepted'), (ga_test.id('g_trip'), ga_test.id('B'), 'accepted'),
  (ga_test.id('g_trip'), ga_test.id('P'), 'pending'),
  (ga_test.id('g_flat'), ga_test.id('A'), 'accepted'), (ga_test.id('g_flat'), ga_test.id('B'), 'accepted'),
  (ga_test.id('g_direct'), ga_test.id('A'), 'accepted'), (ga_test.id('g_direct'), ga_test.id('B'), 'accepted');

-- Rules 1, 2, 9: an accepted member (owner or not) archives for themselves; twice is fine.
select ga_test.act('A');
select ga_test.check(ga_test.archive('g_trip') is null, 'A archives the trip');
select ga_test.check(ga_test.archive('g_trip') is null, 'archiving again succeeds');
select ga_test.check(ga_test.archive('g_flat') is null, 'a member who is not the owner archives');
select ga_test.check((select count(*) from public.group_archives) = 2, 'A sees both archived groups');
select ga_test.check(ga_test.archive('g_direct') = '42501', 'a direct group cannot be archived');
select ga_test.check(ga_test.fails(format('insert into public.group_archives (group_id, user_id) values (%L, %L)',
  ga_test.id('g_trip'), ga_test.id('B'))) = '42501', 'A cannot archive for B');
select ga_test.check(ga_test.fails('update public.group_archives set archived_at = now()') = '42501', 'no updates');
reset role;

-- Personal: B sees none of A's rows and cannot delete them.
select ga_test.act('B');
select ga_test.check(not exists (select 1 from public.group_archives), 'B does not see A''s archived groups');
select ga_test.check(ga_test.rows('delete from public.group_archives') = 0, 'B cannot unarchive for A');
select ga_test.check(ga_test.archive('g_trip') is null, 'B archives the same group separately');
reset role;

-- Invitees, outsiders and signed-out callers can't.
select ga_test.act('P');
select ga_test.check(ga_test.archive('g_trip') = '42501', 'a pending invitee cannot archive');
reset role;
select ga_test.act('X');
select ga_test.check(ga_test.archive('g_trip') = '42501', 'an outsider cannot archive');
reset role;
set local role anon;
select ga_test.check(ga_test.fails('select * from public.group_archives') = '42501', 'anon cannot read');
select ga_test.check(ga_test.archive('g_trip') = '42501', 'anon cannot archive');
reset role;

-- Unarchive removes only my row.
select ga_test.act('A');
select ga_test.check(ga_test.rows(format('delete from public.group_archives where group_id = %L', ga_test.id('g_trip'))) = 1,
                     'A unarchives the trip');
select ga_test.check(ga_test.archive('g_trip') is null, 'A archives it again');
reset role;
select ga_test.check((select count(*) from public.group_archives where group_id = ga_test.id('g_trip')) = 2, 'A and B rows');

-- Rule 8: leaving (leave_group) clears the row; the others' rows stay.
select ga_test.act('B');
select ga_test.check(public.leave_group(ga_test.id('g_trip')) = 'left', 'B leaves an archived group');
reset role;
select ga_test.check((select array_agg(user_id) from public.group_archives where group_id = ga_test.id('g_trip'))
                     = array[ga_test.id('A')], 'leaving clears only B''s row');
-- The owner removing someone clears theirs.
select ga_test.act('B');
select ga_test.check(ga_test.rows(format('delete from public.group_members where group_id = %L and user_id = %L',
  ga_test.id('g_flat'), ga_test.id('A'))) = 1, 'B removes A from the flat');
reset role;
select ga_test.check(not exists (select 1 from public.group_archives where group_id = ga_test.id('g_flat')), 'removal clears it');
-- Deleting the group works and clears it.
select ga_test.act('A');
select ga_test.check(ga_test.fails(format('select public.delete_group(%L)', ga_test.id('g_trip'))) is null, 'owner deletes an archived group');
reset role;
select ga_test.check(not exists (select 1 from public.group_archives where group_id = ga_test.id('g_trip')), 'group deletion clears it');

-- See the migration's header: a second foreign key would break the shipped apps' selects.
select ga_test.check((select count(*) from pg_constraint
  where conrelid = 'public.group_archives'::regclass and contype = 'f') = 1, 'group_members is the only foreign key');

-- Re-applying the migration is harmless.
-- >>> MIGRATION <<<

select 'group archives tests passed';
rollback;
