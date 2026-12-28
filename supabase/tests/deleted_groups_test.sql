-- Tests for migrations/20261228100000_deleted_groups.sql. One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh supabase/tests/deleted_groups_test.sql
--
-- Cast: A owns "Trip" with B and C (B archived it, P is invited); X is an outsider.

begin;

-- The local runner has no pg_cron or vault.
do $$ begin
  if to_regnamespace('cron') is null then
    create schema cron;
    create table cron.job (jobname text primary key, schedule text, command text);
    create function cron.schedule(text, text, text) returns bigint language sql as
      'insert into cron.job values ($1, $2, $3); select 1::bigint';
    create function cron.unschedule(text) returns boolean language sql as
      'delete from cron.job where jobname = $1; select true';
  end if;
  if to_regnamespace('vault') is null then
    create schema vault;
    create table vault.decrypted_secrets (name text, decrypted_secret text);
  end if;
end $$;

-- >>> MIGRATION <<<

create schema dl_test;
create table dl_test.ids (k text primary key, v uuid);
insert into dl_test.ids select k, gen_random_uuid()
  from unnest(array['A', 'B', 'C', 'P', 'X', 'S', 'g_trip', 'g_direct', 'g_solo', 'g_old', 'r', 'ph']) k;
create table dl_test.seen (k text primary key, v text);
create function dl_test.id(p text) returns uuid language sql stable as $$ select v from dl_test.ids where k = p $$;
create function dl_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'DELETED GROUPS TEST FAILED: %', what; end if; end $$;
-- null on success, else the message.
create function dl_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlerrm; end $$;
create function dl_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
create function dl_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', dl_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', dl_test.id(p)::text, true);
  set local role authenticated;
end $$;
create function dl_test.del(g text) returns text language sql as $$
  select dl_test.fails(format('select public.delete_group(%L)', dl_test.id(g))) $$;
create function dl_test.email(p text) returns text language sql stable as $$
  select lower(p) || '-dl-' || substr(dl_test.id(p)::text, 1, 8) || '@example.invalid' $$;
-- Everything the current role can see of a group, as text.
create function dl_test.view(g text) returns text language sql as $$
  select concat_ws(' ',
    'group', (select count(*) from public.groups where id = dl_test.id(g)),
    'members', (select count(*) from public.group_members where group_id = dl_test.id(g)),
    'expenses', (select count(*) from public.expenses where group_id = dl_test.id(g)),
    'splits', (select count(*) from public.expense_splits s join public.expenses e on e.id = s.expenses_id where e.group_id = dl_test.id(g)),
    'debts', (select count(*) from public.get_pair_debts(null) d where d.group_id = dl_test.id(g)),
    'comments', (select count(*) from public.expense_comments where group_id = dl_test.id(g)),
    'messages', (select count(*) from public.group_messages where group_id = dl_test.id(g)),
    'unread', (select count(*) from public.get_group_chat_unread() u where u.group_id = dl_test.id(g)),
    'activity', (select count(*) from public.group_activity where group_id = dl_test.id(g)),
    'repeating', (select count(*) from public.recurring_expenses where group_id = dl_test.id(g)),
    'notices', (select count(*) from public.notifications where group_id = dl_test.id(g)),
    'archived', (select count(*) from public.group_archives where group_id = dl_test.id(g)),
    'files', (select count(*) from storage.objects where name like dl_test.id(g)::text || '/%')) $$;
grant usage on schema dl_test to authenticated, anon;
grant select, insert on all tables in schema dl_test to authenticated, anon;
grant execute on all functions in schema dl_test to authenticated, anon;

insert into auth.users (id, email) select v, dl_test.email(k) from dl_test.ids where length(k) = 1 and k <> 'r';
insert into public.profiles (id, full_name, username)
  select v, 'Dl ' || k, 'dl_' || lower(k) || '_' || substr(v::text, 1, 6) from dl_test.ids where length(k) = 1 and k <> 'r';
insert into public.groups (id, name, created_by, is_direct) values
  (dl_test.id('g_trip'), 'Trip', dl_test.id('A'), false),
  (dl_test.id('g_direct'), 'Direct', dl_test.id('A'), true),
  (dl_test.id('g_solo'), 'Solo', dl_test.id('S'), false);
insert into public.group_members (group_id, user_id, status) values
  (dl_test.id('g_trip'), dl_test.id('A'), 'accepted'), (dl_test.id('g_trip'), dl_test.id('B'), 'accepted'),
  (dl_test.id('g_trip'), dl_test.id('C'), 'accepted'), (dl_test.id('g_trip'), dl_test.id('P'), 'pending'),
  (dl_test.id('g_direct'), dl_test.id('A'), 'accepted'), (dl_test.id('g_direct'), dl_test.id('B'), 'accepted'),
  (dl_test.id('g_solo'), dl_test.id('S'), 'accepted');

select dl_test.act('A');
select public.create_expense_with_splits(
  jsonb_build_object('group_id', dl_test.id('g_trip'), 'paid_by', dl_test.id('A'), 'description', 'Dinner', 'amount', '30.00',
    'currency', 'USD', 'exchange_rate_to_usd', '1', 'category', 'food',
    'receipt_path', dl_test.id('g_trip') || '/' || dl_test.id('r') || '.jpg'),
  jsonb_build_array(jsonb_build_object('user_id', dl_test.id('A'), 'amount_owed', '15.00'),
                    jsonb_build_object('user_id', dl_test.id('B'), 'amount_owed', '15.00')), 'weekly');
insert into public.expense_comments (expense_id, body)
  select id, 'Tasty' from public.expenses where group_id = dl_test.id('g_trip');
insert into public.group_messages (group_id, body) values (dl_test.id('g_trip'), 'Hello');
reset role;
insert into public.group_messages (group_id, author_id, body, photo_path, photo_width, photo_height)
  values (dl_test.id('g_trip'), dl_test.id('A'), '', dl_test.id('g_trip') || '/' || dl_test.id('A') || '/' || dl_test.id('ph') || '.jpg', 10, 10);
insert into storage.objects (bucket_id, name) values
  ('receipts', dl_test.id('g_trip') || '/' || dl_test.id('r') || '.jpg'),
  ('chat-photos', dl_test.id('g_trip') || '/' || dl_test.id('A') || '/' || dl_test.id('ph') || '.jpg'),
  ('receipts', dl_test.id('g_solo') || '/' || dl_test.id('r') || '.jpg');
select dl_test.act('B');
insert into public.group_archives (group_id) values (dl_test.id('g_trip'));
insert into dl_test.seen values ('B before', dl_test.view('g_trip'));
reset role;
insert into dl_test.seen select 'members', string_agg(m::text, '|' order by id) from public.group_members m where group_id = dl_test.id('g_trip');
insert into dl_test.seen select 'code', invite_code from public.groups where id = dl_test.id('g_trip');
select dl_test.check((select v not like '% 0 %' and v not like '% 0' from dl_test.seen where k = 'B before'),
  'B sees something of everything first: ' || (select v from dl_test.seen where k = 'B before'));

-- Rule 1: only the owner deletes, only through delete_group, and not a direct group.
select dl_test.act('B');
select dl_test.check(dl_test.del('g_trip') = 'Only the group owner can delete this group', 'B cannot delete');
reset role;
select dl_test.act('A');
select dl_test.check(dl_test.del('g_direct') is not null, 'a direct group cannot be deleted');
select dl_test.check(dl_test.rows(format('delete from public.groups where id = %L', dl_test.id('g_trip'))) = 0, 'no direct delete');
select dl_test.check(dl_test.fails(format('insert into public.groups (name, created_by, deleted_at) values (''x'', %L, now())', dl_test.id('A'))) is not null,
  'no group is created deleted');
select dl_test.check(dl_test.fails('update public.groups set deleted_at = now()') is not null, 'deleted_at is not writable');
-- Older apps remove the photos it returns: there must be none.
select dl_test.check(public.delete_group(dl_test.id('g_trip')) = '{}'::text[], 'delete returns no photos');
select dl_test.check(public.delete_group(dl_test.id('g_trip')) = '{}'::text[], 'deleting again is harmless');

-- Rule 2: gone for everyone at once, the owner included.
select dl_test.check(dl_test.view('g_trip') !~ '[1-9]', 'A sees nothing: ' || dl_test.view('g_trip'));
select dl_test.check(not exists (select 1 from public.chat_photo_deletions), 'no chat photo is noted for removal');
select dl_test.check(dl_test.rows(format('update public.groups set name = ''y'' where id = %L', dl_test.id('g_trip'))) = 0, 'owner cannot rename it');
select dl_test.check(dl_test.fails(format('insert into public.group_members (group_id, user_id, status) values (%L, %L, ''accepted'')',
  dl_test.id('g_trip'), dl_test.id('A'))) is not null, 'owner cannot add themself back');
select dl_test.check(dl_test.fails(format('select public.reset_group_invite(%L)', dl_test.id('g_trip'))) is not null, 'no invite reset');
select dl_test.check(dl_test.fails(format('insert into public.group_messages (group_id, body) values (%L, ''x'')', dl_test.id('g_trip'))) is not null, 'no message');
reset role;
select dl_test.act('B');
select dl_test.check(dl_test.view('g_trip') !~ '[1-9]', 'B sees nothing: ' || dl_test.view('g_trip'));
select dl_test.check(public.leave_group(dl_test.id('g_trip')) = 'not_member', 'B cannot leave it');
select dl_test.check(dl_test.fails('select * from public.deleted_group_members') is not null, 'no table access');
select dl_test.check(dl_test.fails('select * from public.file_purge_queue') is not null, 'no queue access');
select dl_test.check(dl_test.fails('select public.purge_deleted_groups()') is not null, 'members cannot purge');
reset role;
select dl_test.act('X');
select dl_test.check(dl_test.fails(format('select public.join_group_by_invite(%L)', (select v from dl_test.seen where k = 'code')))
  = 'This invite link is invalid or has been reset', 'the invite link does not work');
reset role;
-- An insert that got past the checks before the deletion committed.
select dl_test.check(dl_test.fails(format('insert into public.group_members (group_id, user_id, status) values (%L, %L, ''accepted'')',
  dl_test.id('g_trip'), dl_test.id('X'))) = 'This group was deleted', 'nobody slips in');

-- Rule 3: the list. Accepted members only.
select dl_test.act('B');
select dl_test.check((select (name, deleted_by_name, days_left) = ('Trip'::text, 'Dl A'::text, 31) from public.get_deleted_groups()), 'B sees it with 31 days');
reset role;
select dl_test.act('P');
select dl_test.check(not exists (select 1 from public.get_deleted_groups()), 'the invitee does not');
select dl_test.check(public.restore_group(dl_test.id('g_trip')) = 'not_found', 'the invitee cannot restore');
reset role;
select dl_test.act('X');
select dl_test.check(not exists (select 1 from public.get_deleted_groups()), 'an outsider does not');
select dl_test.check(public.restore_group(dl_test.id('g_trip')) = 'not_found', 'an outsider cannot restore');
reset role;
set local role anon;
select dl_test.check(dl_test.fails('select * from public.get_deleted_groups()') is not null
  and dl_test.fails(format('select public.restore_group(%L)', dl_test.id('g_trip'))) is not null, 'signed out: neither');
reset role;

-- Rule 6: repeating expenses wait.
update public.recurring_expenses set next_run = current_date - 8 where group_id = dl_test.id('g_trip');
select public.process_recurring_expenses();
select dl_test.check((select count(*) from public.expenses where group_id = dl_test.id('g_trip')) = 1, 'no repeating expense while deleted');

-- Rule 4: any member restores; everything is as before, for everyone.
select dl_test.act('B');
select dl_test.check(public.restore_group(dl_test.id('g_trip')) = 'restored', 'B restores');
select dl_test.check(dl_test.view('g_trip') = (select v from dl_test.seen where k = 'B before'), 'B sees what they saw: ' || dl_test.view('g_trip'));
select dl_test.check(not exists (select 1 from public.get_deleted_groups()), 'off the list');
reset role;
select dl_test.check((select string_agg(m::text, '|' order by id) from public.group_members m where group_id = dl_test.id('g_trip'))
  = (select v from dl_test.seen where k = 'members'), 'same member rows, the pending invite included');
select dl_test.check((select (invite_code, created_by, deleted_at is null, deleted_by is null)
  = ((select v from dl_test.seen where k = 'code'), dl_test.id('A'), true, true) from public.groups where id = dl_test.id('g_trip')), 'same code and owner');
select dl_test.check(not exists (select 1 from public.deleted_group_members), 'nothing left behind');
select dl_test.act('C');
select dl_test.check(public.restore_group(dl_test.id('g_trip')) = 'restored', 'a slower second tap succeeds');
reset role;
select public.process_recurring_expenses();
select dl_test.check((select count(*) from public.expenses where group_id = dl_test.id('g_trip')) = 3, 'the missed runs are added');

-- Rule 5: the last day, then gone.
select dl_test.act('A');
select public.delete_group(dl_test.id('g_trip'));
reset role;
update public.groups set deleted_at = now() - interval '30 days 1 hour' where id = dl_test.id('g_trip');
select dl_test.check(public.purge_deleted_groups() = 0, 'kept on the last day');
select dl_test.act('C');
select dl_test.check((select days_left from public.get_deleted_groups()) = 1, '1 day left');
reset role;
update public.groups set deleted_at = now() - interval '31 days' where id = dl_test.id('g_trip');
select dl_test.act('C');
select dl_test.check(not exists (select 1 from public.get_deleted_groups()), 'off the list after 31 days');
select dl_test.check(public.restore_group(dl_test.id('g_trip')) = 'not_found', 'too late');
reset role;
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
select dl_test.check(public.request_file_purge() is null, 'no files, no request');
select dl_test.check(public.purge_deleted_groups() = 1, 'purged');
select dl_test.check(not exists (select 1 from public.groups where id = dl_test.id('g_trip'))
  and not exists (select 1 from public.expenses where group_id = dl_test.id('g_trip'))
  and not exists (select 1 from public.group_messages where group_id = dl_test.id('g_trip')), 'everything is deleted');
select dl_test.check(not exists (select 1 from public.deleted_group_members), 'members gone');
select dl_test.check((select count(*) from public.file_purge_queue where path like dl_test.id('g_trip')::text || '/%') = 2, 'both photos queued');
select dl_test.check(exists (select 1 from public.groups where id = dl_test.id('g_solo')), 'other groups stay');
delete from vault.decrypted_secrets where name = 'push_webhook_secret';
select dl_test.check(public.request_file_purge() is null, 'no secret, no request');
insert into vault.decrypted_secrets (name, decrypted_secret) values ('push_webhook_secret', 's3');
select dl_test.check(public.request_file_purge() is not null, 'files, so a request');
select dl_test.check((select url like '%/purge-files' and headers ->> 'x-push-secret' = 's3' from net.http_request_queue order by id desc limit 1), 'to purge-files');
select dl_test.check((select count(*) from cron.job where jobname = 'purge-deleted-groups') <= 1, 'one job');

-- Rule 7: account deletion. The owner of a deleted group goes: it stays restorable, with a new owner.
insert into public.groups (id, name, created_by) values (dl_test.id('g_old'), 'Old', dl_test.id('A'));
insert into public.group_members (group_id, user_id, status) values
  (dl_test.id('g_old'), dl_test.id('A'), 'accepted'), (dl_test.id('g_old'), dl_test.id('C'), 'accepted');
select dl_test.act('A');
select public.delete_group(dl_test.id('g_old'));
select dl_test.check(public.delete_my_account(dl_test.email('A')) = 'deleted', 'A deletes the account');
reset role;
select dl_test.act('C');
select dl_test.check((select name from public.get_deleted_groups()) = 'Old', 'C can still see it');
select dl_test.check(public.restore_group(dl_test.id('g_old')) = 'restored', 'C restores it');
select dl_test.check((select created_by from public.groups where id = dl_test.id('g_old')) = dl_test.id('C'), 'C is the owner now');
select dl_test.check((select count(*) from public.group_members where group_id = dl_test.id('g_old')) = 2, 'A stays as a deleted user');
reset role;
-- The last one in a deleted group goes: the group goes too, its photos are queued.
select dl_test.act('S');
select public.delete_group(dl_test.id('g_solo'));
select dl_test.check(public.delete_my_account(dl_test.email('S')) = 'deleted', 'S deletes the account');
reset role;
select dl_test.check(not exists (select 1 from public.groups where id = dl_test.id('g_solo')), 'the solo group is gone');
select dl_test.check(exists (select 1 from public.file_purge_queue where path like dl_test.id('g_solo')::text || '/%'), 'its photo is queued');

-- PostgREST embeds (groups -> profiles, group_members -> groups) must stay unambiguous.
select dl_test.check((select count(*) from pg_constraint where conrelid = 'public.groups'::regclass
  and confrelid = 'public.profiles'::regclass and contype = 'f') = 1, 'one foreign key from groups to profiles');
select dl_test.check((select count(*) from pg_constraint where conrelid = 'public.deleted_group_members'::regclass
  and contype = 'f') = 1, 'one foreign key from deleted_group_members');

select 'deleted groups tests passed';
rollback;
