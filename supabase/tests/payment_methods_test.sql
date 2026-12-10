-- Tests for migrations/20261210120000_payment_methods.sql. One transaction, ends in ROLLBACK.
--
--   sed '/^-- >>> MIGRATION <<<$/r supabase/migrations/20261210120000_payment_methods.sql' \
--     supabase/tests/payment_methods_test.sql | psql "$DATABASE_URL" -v ON_ERROR_STOP=1

begin;

-- >>> MIGRATION <<<

create schema pm_test;
create table pm_test.ids (k text primary key, v uuid);
insert into pm_test.ids
  select k, gen_random_uuid() from unnest(array[
    'A', 'B', 'C', 'D', 'X', 'E', 'F', 'G', 'DA', 'DB', 'ZD',
    'g_main', 'g_other', 'g_direct']) k;
create function pm_test.id(p text) returns uuid language sql stable as $$ select v from pm_test.ids where k = p $$;
create function pm_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'PAYMENT METHODS TEST FAILED: %', what; end if; end $$;
-- Runs a statement as the current role; returns null on success, else 'SQLSTATE: message'.
create function pm_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate || ': ' || sqlerrm; end $$;
-- Rows affected by a statement run as the current role.
create function pm_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
create function pm_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pm_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pm_test.id(p)::text, true);
  set local role authenticated;
end $$;
create function pm_test.act_none() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  set local role authenticated;
end $$;
create function pm_test.act_anon() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  set local role anon;
end $$;
-- Comma-joined "kind:handle" of get_payment_methods(target), in returned order; '' when none.
create function pm_test.rpc(p_target text) returns text language sql stable as $$
  select coalesce(string_agg(kind || ':' || handle, ',' order by sort_order, kind), '')
  from public.get_payment_methods(pm_test.id(p_target)) $$;
grant usage on schema pm_test to authenticated, anon;
grant select on all tables in schema pm_test to authenticated, anon;
grant execute on all functions in schema pm_test to authenticated, anon;

insert into auth.users (id, email)
  select v, lower(k) || '-pm-' || substr(v::text, 1, 8) || '@example.invalid' from pm_test.ids where k not like 'g\_%';
insert into public.profiles (id, full_name, username)
  select v, 'Pm ' || k, 'pm_' || lower(k) || '_' || substr(v::text, 1, 6) from pm_test.ids where k not like 'g\_%';
insert into public.groups (id, name, created_by, is_direct) values
  (pm_test.id('g_main'), 'PM Main', pm_test.id('A'), false),
  (pm_test.id('g_other'), 'PM Other', pm_test.id('E'), false),
  (pm_test.id('g_direct'), 'Direct', pm_test.id('DA'), true);
insert into public.group_members (group_id, user_id, status) values
  (pm_test.id('g_main'), pm_test.id('A'), 'accepted'),
  (pm_test.id('g_main'), pm_test.id('B'), 'accepted'),
  (pm_test.id('g_main'), pm_test.id('C'), 'pending'),
  (pm_test.id('g_main'), pm_test.id('D'), 'accepted'),
  (pm_test.id('g_main'), pm_test.id('ZD'), 'accepted'),
  (pm_test.id('g_other'), pm_test.id('E'), 'accepted'),
  (pm_test.id('g_other'), pm_test.id('F'), 'accepted'),
  (pm_test.id('g_direct'), pm_test.id('DA'), 'accepted'),
  (pm_test.id('g_direct'), pm_test.id('DB'), 'accepted');
-- D is removed from g_main below (before the RPC checks). X never joined anything. G is pending
-- in g_other only.
insert into public.group_members (group_id, user_id, status) values (pm_test.id('g_other'), pm_test.id('G'), 'pending');

-- ============================ structure ============================
select pm_test.check((select relrowsecurity from pg_class where oid = 'public.payment_methods'::regclass), 'RLS enabled');
select pm_test.check((select count(*) from pg_policies where schemaname = 'public' and tablename = 'payment_methods') = 4, 'four policies');
select pm_test.check(not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'payment_methods'
  and roles::text <> '{authenticated}'), 'policies are for authenticated only');
select pm_test.check(not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'payment_methods'
  and column_name ~* '(account|routing|iban|card|bank|swift|sort_code)'), 'no bank-like columns');
select pm_test.check((select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'payment_methods') = 7, 'exactly 7 columns');
select pm_test.check(not has_table_privilege('anon', 'public.payment_methods', 'select')
  and not has_table_privilege('anon', 'public.payment_methods', 'insert')
  and not has_table_privilege('anon', 'public.payment_methods', 'update')
  and not has_table_privilege('anon', 'public.payment_methods', 'delete'), 'anon has no table access');
select pm_test.check(has_table_privilege('authenticated', 'public.payment_methods', 'select')
  and has_table_privilege('authenticated', 'public.payment_methods', 'delete')
  and not has_table_privilege('authenticated', 'public.payment_methods', 'update')
  and not has_table_privilege('authenticated', 'public.payment_methods', 'insert')
  and has_column_privilege('authenticated', 'public.payment_methods', 'handle', 'update')
  and has_column_privilege('authenticated', 'public.payment_methods', 'sort_order', 'update')
  and not has_column_privilege('authenticated', 'public.payment_methods', 'user_id', 'update')
  and not has_column_privilege('authenticated', 'public.payment_methods', 'kind', 'update')
  and has_column_privilege('authenticated', 'public.payment_methods', 'kind', 'insert')
  and not has_column_privilege('authenticated', 'public.payment_methods', 'user_id', 'insert'), 'column grants are minimal');
select pm_test.check(has_function_privilege('authenticated', 'public.get_payment_methods(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.get_payment_methods(uuid)', 'execute'), 'RPC: authenticated yes, anon no');
select pm_test.check((select prosecdef and provolatile = 's' and array_to_string(proconfig, ',') like '%search_path=""%' from pg_proc
  where oid = 'public.get_payment_methods(uuid)'::regprocedure), 'RPC is security definer, stable, empty search_path');
select pm_test.check(not has_function_privilege('authenticated', 'public.payment_methods_before_update()', 'execute')
  and not has_function_privilege('authenticated', 'public._clear_payment_methods_on_delete()', 'execute')
  and not has_function_privilege('anon', 'public._clear_payment_methods_on_delete()', 'execute'), 'trigger functions not executable by clients');

-- ============================ handle helper (direct, no table) ============================
select pm_test.check(public._payment_handle_ok(t.k, t.h) = t.ok, 'helper ' || t.k || ' ' || quote_literal(t.h))
from (values
  ('venmo', 'abcde', true), ('venmo', 'Ab-Cd_12', true), ('venmo', repeat('a', 30), true), ('venmo', repeat('a', 31), false),
  ('venmo', 'abcd', false), ('venmo', '', false), ('venmo', '@abcde', false), ('venmo', 'ab cde', false),
  ('venmo', 'abc.de', false), ('venmo', 'abcd' || chr(233), false), ('venmo', 'abcde' || chr(10), false),
  ('cashapp', 'a', true), ('cashapp', 'Jane123', true), ('cashapp', repeat('a', 20), true), ('cashapp', repeat('a', 21), false),
  ('cashapp', '123', false), ('cashapp', '$jane', false), ('cashapp', 'ja ne', false), ('cashapp', 'jane_1', false),
  ('cashapp', 'jan' || chr(233), false), ('cashapp', '', false),
  ('paypal', 'a', true), ('paypal', 'Jane123', true), ('paypal', '123', true), ('paypal', repeat('a', 20), true),
  ('paypal', repeat('a', 21), false), ('paypal', 'jane-doe', false), ('paypal', 'jane_doe', false), ('paypal', 'jane doe', false),
  ('paypal', '', false), ('paypal', 'jane' || chr(65313), false),
  ('zelle', 'abcde', false), (null, 'abcde', false)
) as t(k, h, ok);

-- ============================ own CRUD (A) ============================
select pm_test.act('A');
select pm_test.check(pm_test.rows($q$insert into public.payment_methods (kind, handle, sort_order) values ('venmo', 'Alice-V1', 0)$q$) = 1, 'A inserts venmo');
select pm_test.check(pm_test.rows($q$insert into public.payment_methods (kind, handle, sort_order) values ('cashapp', 'AliceCash', 1)$q$) = 1, 'A inserts cashapp');
select pm_test.check(pm_test.rows($q$insert into public.payment_methods (kind, handle) values ('paypal', 'AlicePP')$q$) = 1, 'A inserts paypal, sort_order defaults');
select pm_test.check((select count(*) from public.payment_methods) = 3, 'A sees exactly own 3 rows');
select pm_test.check((select user_id from public.payment_methods where kind = 'venmo') = pm_test.id('A'), 'user_id filled from auth.uid()');
select pm_test.check((select sort_order from public.payment_methods where kind = 'paypal') = 0, 'sort_order default 0');
select pm_test.check(pm_test.rows($q$update public.payment_methods set handle = 'Alice-V2' where kind = 'venmo'$q$) = 1, 'A edits handle');
select pm_test.check((select handle from public.payment_methods where kind = 'venmo') = 'Alice-V2', 'handle changed');
select pm_test.check(pm_test.rows($q$update public.payment_methods set sort_order = 5 where kind = 'paypal'$q$) = 1, 'A reorders');
select pm_test.check((select updated_at from public.payment_methods where kind = 'venmo') >= (select created_at from public.payment_methods where kind = 'venmo'), 'updated_at set');
select pm_test.check(pm_test.rows($q$delete from public.payment_methods where kind = 'paypal'$q$) = 1, 'A removes paypal');
select pm_test.check((select count(*) from public.payment_methods) = 2, 'two left');
reset role;

-- ============================ one row per kind, kind list, handle shapes ============================
select pm_test.act('A');
select pm_test.check(pm_test.fails($q$insert into public.payment_methods (kind, handle) values ('venmo', 'Another1')$q$) like '23505:%', 'duplicate kind rejected');
select pm_test.check(pm_test.fails($q$insert into public.payment_methods (kind, handle) values ('zelle', 'abcdef')$q$) like '23514:%', 'kind outside the list rejected');
select pm_test.check(pm_test.fails($q$insert into public.payment_methods (kind, handle) values ('PAYPAL', 'abcdef')$q$) like '23514:%', 'kind is case sensitive');
select pm_test.check(pm_test.fails($q$insert into public.payment_methods (kind, handle) values (null, 'abcdef')$q$) like '23502:%', 'null kind rejected');
select pm_test.check(pm_test.fails($q$insert into public.payment_methods (kind, handle) values ('paypal', null)$q$) like '23502:%', 'null handle rejected');
select pm_test.check(pm_test.fails($q$insert into public.payment_methods (kind, handle, sort_order) values ('paypal', 'AlicePP', -1)$q$) like '23514:%', 'negative sort_order rejected');
select pm_test.check(pm_test.fails($q$update public.payment_methods set sort_order = -1 where kind = 'venmo'$q$) like '23514:%', 'negative sort_order rejected on update');
-- Bad handles: insert paypal (A has no paypal now) and expect a check violation each time;
-- venmo and cashapp via update of A's existing rows.
select pm_test.check(pm_test.fails(format('insert into public.payment_methods (kind, handle) values (%L, %L)', 'paypal', t.h)) like '23514:%',
  'paypal rejects ' || quote_literal(t.h))
from (values (''), (' '), ('alice pp'), ('alice-pp'), ('alice_pp'), ('@alice'), ('$alice'), ('paypal.me/alice'), (repeat('a', 21)),
  ('alic' || chr(233)), ('alice' || chr(12354)), (chr(65313) || 'lice'), ('alice' || chr(10)), (' alice')) as t(h);
select pm_test.check(pm_test.fails(format('update public.payment_methods set handle = %L where kind = %L', t.h, 'venmo')) like '23514:%',
  'venmo rejects ' || quote_literal(t.h))
from (values (''), ('abcd'), ('@alice1'), ('$alice1'), ('ali ce1'), ('alice.1'), (repeat('a', 31)), ('alic' || chr(233) || '1'),
  ('alice' || chr(12354)), ('alice1' || chr(10)), (' alice1'), ('alice1 ')) as t(h);
select pm_test.check(pm_test.fails(format('update public.payment_methods set handle = %L where kind = %L', t.h, 'cashapp')) like '23514:%',
  'cashapp rejects ' || quote_literal(t.h))
from (values (''), ('$alice'), ('@alice'), ('ali ce'), ('alice_1'), ('alice-1'), ('12345'), (repeat('a', 21)), ('alic' || chr(233)),
  ('alice' || chr(12354)), ('alice' || chr(10)), (' alice')) as t(h);
-- Good edge handles are accepted.
select pm_test.check(pm_test.fails($q$update public.payment_methods set handle = repeat('a', 30) where kind = 'venmo'$q$) is null, 'venmo 30 chars ok');
select pm_test.check(pm_test.fails($q$update public.payment_methods set handle = 'a-b_c' where kind = 'venmo'$q$) is null, 'venmo - and _ ok');
select pm_test.check(pm_test.fails($q$update public.payment_methods set handle = 'x' where kind = 'cashapp'$q$) is null, 'cashapp 1 letter ok');
select pm_test.check(pm_test.fails($q$update public.payment_methods set handle = '1234567890123456789a' where kind = 'cashapp'$q$) is null, 'cashapp 20 chars with one letter ok');
select pm_test.check(pm_test.fails($q$insert into public.payment_methods (kind, handle) values ('paypal', '123')$q$) is null, 'paypal digits only ok');
select pm_test.check(pm_test.rows($q$delete from public.payment_methods where kind = 'paypal'$q$) = 1, 'cleanup paypal');
-- restore A's rows to the known values used below
select pm_test.check(pm_test.rows($q$update public.payment_methods set handle = 'Alice-V2', sort_order = 0 where kind = 'venmo'$q$) = 1, 'restore venmo');
select pm_test.check(pm_test.rows($q$update public.payment_methods set handle = 'AliceCash', sort_order = 1 where kind = 'cashapp'$q$) = 1, 'restore cashapp');
select pm_test.check(pm_test.rows($q$insert into public.payment_methods (kind, handle, sort_order) values ('paypal', 'AlicePP', 2)$q$) = 1, 'restore paypal');
-- user_id cannot be spoofed or changed, kind cannot be changed
select pm_test.check(pm_test.fails(format('insert into public.payment_methods (user_id, kind, handle) values (%L, %L, %L)', pm_test.id('B'), 'venmo', 'Bobby-V1')) like '42501:%', 'insert with an explicit user_id refused (column grant)');
select pm_test.check(pm_test.fails(format('update public.payment_methods set user_id = %L where kind = %L', pm_test.id('B'), 'venmo')) like '42501:%', 'cannot change user_id');
select pm_test.check(pm_test.fails($q$update public.payment_methods set kind = 'paypal' where kind = 'venmo'$q$) like '42501:%', 'cannot change kind');
select pm_test.check(pm_test.fails($q$update public.payment_methods set created_at = now() where kind = 'venmo'$q$) like '42501:%', 'cannot change created_at');
reset role;

-- ============================ other users cannot touch A's rows ============================
select pm_test.act('B');
select pm_test.check((select count(*) from public.payment_methods) = 0, 'B (group-mate) direct select sees 0 rows');
select pm_test.check(pm_test.rows($q$select * from public.payment_methods where true$q$) = 0, 'B direct select returns 0 (statement form)');
select pm_test.check(pm_test.rows($q$update public.payment_methods set handle = 'Hijack12345'$q$) = 0, 'B cannot update A rows');
select pm_test.check(pm_test.rows($q$delete from public.payment_methods$q$) = 0, 'B cannot delete A rows');
select pm_test.check(pm_test.rows($q$insert into public.payment_methods (kind, handle) values ('venmo', 'Bobby-V1')$q$) = 1, 'B inserts own venmo');
select pm_test.check(pm_test.fails(format('insert into public.payment_methods (user_id, kind, handle) values (%L, %L, %L)', pm_test.id('A'), 'paypal', 'Hijack')) like '42501:%', 'B cannot insert as A');
select pm_test.check((select count(*) from public.payment_methods) = 1 and (select handle from public.payment_methods) = 'Bobby-V1', 'B sees only own row');
reset role;
select pm_test.check((select handle from public.payment_methods where user_id = pm_test.id('A') and kind = 'venmo') = 'Alice-V2'
  and (select count(*) from public.payment_methods where user_id = pm_test.id('A')) = 3, 'A rows untouched');
select pm_test.act('X');
select pm_test.check((select count(*) from public.payment_methods) = 0, 'X (stranger) direct select sees nothing');
select pm_test.check(pm_test.rows($q$delete from public.payment_methods$q$) = 0, 'X cannot delete');
reset role;
select pm_test.act_anon();
select pm_test.check(pm_test.fails($q$select * from public.payment_methods$q$) like '42501:%', 'anon cannot select the table');
select pm_test.check(pm_test.fails($q$insert into public.payment_methods (kind, handle) values ('venmo', 'Anon-V123')$q$) like '42501:%', 'anon cannot insert');
reset role;

-- ============================ RPC ============================
select pm_test.act('A');
select pm_test.check(pm_test.rpc('A') = 'venmo:Alice-V2,cashapp:AliceCash,paypal:AlicePP', 'self gets own list in sort order: ' || pm_test.rpc('A'));
select pm_test.check(pm_test.rpc('B') = 'venmo:Bobby-V1', 'A (group-mate) gets B list');
select pm_test.check(pm_test.rpc('X') = '', 'A gets nothing for a stranger');
select pm_test.check(pm_test.rpc('C') = '', 'A gets nothing for a pending member');
select pm_test.check(pm_test.fails($q$select * from public.get_payment_methods(null)$q$) is null and (select count(*) from public.get_payment_methods(null)) = 0, 'null target returns nothing');
reset role;
select pm_test.act('B');
select pm_test.check(pm_test.rpc('A') = 'venmo:Alice-V2,cashapp:AliceCash,paypal:AlicePP', 'group-mate gets the list in sort order');
-- reorder: sort_order is the order, ties break by kind
reset role;
select pm_test.act('A');
select pm_test.check(pm_test.rows($q$update public.payment_methods set sort_order = 0 where kind in ('paypal', 'cashapp')$q$) = 2, 'tie sort_order');
select pm_test.check(pm_test.rows($q$update public.payment_methods set sort_order = 3 where kind = 'venmo'$q$) = 1, 'venmo last');
reset role;
select pm_test.act('B');
select pm_test.check(pm_test.rpc('A') = 'cashapp:AliceCash,paypal:AlicePP,venmo:Alice-V2', 'ties break by kind, reordered list: ' || pm_test.rpc('A'));
reset role;
-- non-members get nothing
select pm_test.act('X');
select pm_test.check(pm_test.rpc('A') = '', 'non-member gets nothing');
reset role;
select pm_test.act('E');
select pm_test.check(pm_test.rpc('A') = '', 'member of another group only gets nothing');
reset role;
select pm_test.act('D');
select pm_test.check(pm_test.rpc('A') = 'cashapp:AliceCash,paypal:AlicePP,venmo:Alice-V2', 'D can still see A while a member');
reset role;
delete from public.group_members where group_id = pm_test.id('g_main') and user_id = pm_test.id('D');
select pm_test.act('D');
select pm_test.check(pm_test.rpc('A') = '', 'removed / former member gets nothing');
reset role;
-- pending (not accepted) member gets nothing, even though the target is accepted in the group
select pm_test.act('C');
select pm_test.check(pm_test.rpc('A') = '', 'pending member gets nothing');
reset role;
-- a target who is only pending in the shared group is not visible either
insert into public.payment_methods (user_id, kind, handle) values (pm_test.id('C'), 'paypal', 'CarolPP');
select pm_test.act('A');
select pm_test.check(pm_test.rpc('C') = '', 'target pending in the only shared group is hidden');
reset role;
-- members of another group see each other's methods there, but not A's
insert into public.payment_methods (user_id, kind, handle) values (pm_test.id('F'), 'venmo', 'Frank-V12');
select pm_test.act('E');
select pm_test.check(pm_test.rpc('F') = 'venmo:Frank-V12', 'other group: member gets the list');
reset role;
select pm_test.act('G');
select pm_test.check(pm_test.rpc('F') = '', 'pending in that group: nothing');
reset role;
-- direct (You & X) group counts
insert into public.payment_methods (user_id, kind, handle) values (pm_test.id('DB'), 'cashapp', 'DeeBee');
select pm_test.act('DA');
select pm_test.check(pm_test.rpc('DB') = 'cashapp:DeeBee', 'direct group member gets the list');
reset role;
-- someone who leaves the group loses access (membership row removed)
delete from public.group_members where group_id = pm_test.id('g_main') and user_id = pm_test.id('B');
select pm_test.act('B');
select pm_test.check(pm_test.rpc('A') = '', 'after leaving the group: nothing');
select pm_test.check(pm_test.rpc('B') = 'venmo:Bobby-V1', 'still gets own list');
reset role;
-- not signed in / anon
select pm_test.act_none();
select pm_test.check((select count(*) from public.get_payment_methods(pm_test.id('A'))) = 0, 'no auth.uid(): nothing');
reset role;
select pm_test.act_anon();
select pm_test.check(pm_test.fails(format('select * from public.get_payment_methods(%L)', pm_test.id('A'))) like '42501:%', 'anon cannot execute the RPC');
reset role;
-- the RPC returns only kind, handle, sort_order
select pm_test.check(pg_get_function_result('public.get_payment_methods(uuid)'::regprocedure) = 'TABLE(kind text, handle text, sort_order integer)', 'RPC columns');

-- ============================ deleted accounts ============================
-- ZD is a member of g_main; the RPC hides a deleted account even before the trigger runs.
insert into public.payment_methods (user_id, kind, handle) values (pm_test.id('ZD'), 'venmo', 'Zed-Venmo');
select pm_test.act('A');
select pm_test.check(pm_test.rpc('ZD') = 'venmo:Zed-Venmo', 'ZD visible while the account exists');
reset role;
update auth.users set deleted_at = now() where id = pm_test.id('ZD');
select pm_test.act('A');
select pm_test.check(pm_test.rpc('ZD') = '', 'RPC hides a deleted account');
reset role;
-- delete_my_account anonymizes the profile: the trigger removes the rows
select pm_test.check((select count(*) from public.payment_methods where user_id = pm_test.id('ZD')) = 1, 'row still there before anonymize');
update public.profiles set full_name = 'Deleted user', username = null where id = pm_test.id('ZD');
select pm_test.check((select count(*) from public.payment_methods where user_id = pm_test.id('ZD')) = 0, 'anonymizing the profile removes the rows');
-- an ordinary rename does not
select pm_test.check((select count(*) from public.payment_methods where user_id = pm_test.id('A')) = 3, 'A has rows before rename');
update public.profiles set full_name = 'Alice Renamed' where id = pm_test.id('A');
select pm_test.check((select count(*) from public.payment_methods where user_id = pm_test.id('A')) = 3, 'rename keeps rows');
-- a user who names themselves "Deleted user" but keeps a username keeps their rows
update public.profiles set full_name = 'Deleted user' where id = pm_test.id('A');
select pm_test.check((select count(*) from public.payment_methods where user_id = pm_test.id('A')) = 3, 'full_name alone does not delete rows');
-- a real profile delete cascades (no other references on this throwaway user)
delete from public.group_members where user_id = pm_test.id('DB');
delete from public.payment_methods where user_id = pm_test.id('C');
insert into public.payment_methods (user_id, kind, handle) values (pm_test.id('C'), 'paypal', 'CarolPP');
delete from public.group_members where user_id = pm_test.id('C');
delete from public.profiles where id = pm_test.id('C');
select pm_test.check((select count(*) from public.payment_methods where user_id = pm_test.id('C')) = 0, 'profile delete cascades');

select 'ALL PAYMENT METHODS TESTS PASSED' as result;
rollback;
