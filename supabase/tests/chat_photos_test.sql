-- Tests for migrations/20261222130000_chat_photos.sql (specs/chat-photos.md).
-- One transaction, ends in ROLLBACK.
--   supabase/tests/local/run.sh \
--     supabase/tests/chat_photos_test.sql:supabase/migrations/20261222130000_chat_photos.sql
-- (the migration is re-runnable, so this also works on a snapshot that includes it)

begin;

-- >>> MIGRATION <<<

create schema cp_test;
create table cp_test.ids (k text primary key, v uuid);
insert into cp_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'P', 'X', 'G', 'H', 'F1', 'F2', 'F3', 'F4']) k;
create table cp_test.vars (k text primary key, v bigint);
create function cp_test.id(p text) returns uuid language sql stable as $$ select v from cp_test.ids where k = p $$;
create function cp_test.v(p text) returns bigint language sql stable as $$ select v from cp_test.vars where k = p $$;
create function cp_test.path(g text, u text, f text) returns text language sql stable as $$
  select cp_test.id(g) || '/' || cp_test.id(u) || '/' || cp_test.id(f) || '.jpg' $$;
create function cp_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'CHAT PHOTOS TEST FAILED: %', what; end if; end $$;
create function cp_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlstate || ': ' || sqlerrm; end $$;
create function cp_test.rows(q text) returns int language plpgsql as $$
declare n int; begin execute q; get diagnostics n = row_count; return n; end $$;
create function cp_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', cp_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', cp_test.id(p)::text, true);
  set local role authenticated;
end $$;
create function cp_test.post(g text, p_body text, p_path text, w int default 1600, h int default 1200) returns bigint language plpgsql as $$
declare v bigint;
begin
  insert into public.group_messages (group_id, body, photo_path, photo_width, photo_height)
  values (cp_test.id(g), p_body, p_path, w, h) returning id into v;
  return v;
end $$;
create function cp_test.upload(p_path text) returns void language sql as $$
  insert into storage.objects (bucket_id, name) values ('chat-photos', p_path) $$;
create function cp_test.sees(p_path text) returns boolean language sql stable as $$
  select exists (select 1 from storage.objects where bucket_id = 'chat-photos' and name = p_path) $$;
grant usage on schema cp_test to authenticated, anon;
grant select, insert on all tables in schema cp_test to authenticated, anon;
grant execute on all functions in schema cp_test to authenticated, anon;

-- A and B accepted in G, P pending in G, X only in H (with A).
insert into auth.users (id, email) select v, lower(k) || '-cp-' || substr(v::text, 1, 8) || '@example.invalid'
  from cp_test.ids where k in ('A', 'B', 'P', 'X');
insert into public.profiles (id, full_name) select v, 'Cp' || k || ' Person' from cp_test.ids where k in ('A', 'B', 'P', 'X');
insert into public.groups (id, name, created_by) values
  (cp_test.id('G'), 'CP Group', cp_test.id('A')), (cp_test.id('H'), 'CP Other', cp_test.id('X'));
insert into public.group_members (group_id, user_id, status) values
  (cp_test.id('G'), cp_test.id('A'), 'accepted'), (cp_test.id('G'), cp_test.id('B'), 'accepted'),
  (cp_test.id('G'), cp_test.id('P'), 'pending'), (cp_test.id('H'), cp_test.id('X'), 'accepted'),
  (cp_test.id('H'), cp_test.id('A'), 'accepted');

-- ============================ structure ============================
select cp_test.check((select relrowsecurity from pg_class where oid = 'public.chat_photo_deletions'::regclass), 'RLS enabled');
select cp_test.check(not has_table_privilege('anon', 'public.chat_photo_deletions', 'select')
  and not has_table_privilege('authenticated', 'public.chat_photo_deletions', 'insert')
  and not has_column_privilege('authenticated', 'public.group_messages', 'photo_path', 'update')
  and not has_function_privilege('anon', 'public._may_read_chat_photo(text)', 'execute')
  and not has_function_privilege('anon', 'public.get_group_messages(uuid, bigint, int)', 'execute')
  and has_function_privilege('authenticated', 'public.get_group_messages(uuid, bigint, int)', 'execute'), 'grants');

-- ============================ upload ============================
select cp_test.act('A');
select cp_test.upload(cp_test.path('G', 'A', 'F1'));
select cp_test.upload(cp_test.path('G', 'A', 'F2'));
select cp_test.check(cp_test.fails(format('select cp_test.upload(%L)', cp_test.path('G', 'B', 'F3'))) like '42501%', 'not into another member''s folder');
select cp_test.check(cp_test.fails(format('select cp_test.upload(%L)', cp_test.id('G') || '/' || cp_test.id('F3') || '.jpg')) like '42501%', 'not outside a user folder');
select cp_test.check(cp_test.fails(format('select cp_test.upload(%L)', cp_test.id('G') || '/' || cp_test.id('A') || '/x.png')) like '42501%', 'only <uuid>.jpg');
select cp_test.act('X');
select cp_test.check(cp_test.fails(format('select cp_test.upload(%L)', cp_test.path('G', 'X', 'F3'))) like '42501%', 'outsider can''t upload');
select cp_test.act('P');
select cp_test.check(cp_test.fails(format('select cp_test.upload(%L)', cp_test.path('G', 'P', 'F3'))) like '42501%', 'pending invitee can''t upload');
select cp_test.act('B');
select cp_test.check(not cp_test.sees(cp_test.path('G', 'A', 'F1')), 'an unsent photo is private to its uploader');

-- ============================ send ============================
select cp_test.act('A');
select cp_test.check(cp_test.sees(cp_test.path('G', 'A', 'F1')), 'uploader sees the uploaded photo');
insert into cp_test.vars select 'm1', cp_test.post('G', '  ', cp_test.path('G', 'A', 'F1'));
insert into cp_test.vars select 'm2', cp_test.post('G', ' Lunch! ', cp_test.path('G', 'A', 'F2'), 900, 1600);
select cp_test.check((select body = '' and photo_width = 1600 and photo_height = 1200 from public.group_messages where id = cp_test.v('m1')), 'photo without a caption');
select cp_test.check((select body = 'Lunch!' from public.group_messages where id = cp_test.v('m2')), 'caption is trimmed');
select cp_test.check(cp_test.fails($q$select cp_test.post('G', ' ', null, null, null)$q$) like '23514:%empty%', 'no text and no photo');
select cp_test.check(cp_test.fails(format($q$select cp_test.post('G', repeat('a', 2001), %L)$q$, cp_test.path('G', 'A', 'F3'))) like '23514:%2000%', 'caption limit');
select cp_test.check(cp_test.fails(format($q$select cp_test.post('G', 'x', %L)$q$, cp_test.path('G', 'B', 'F3'))) like '23514:%photo%', 'someone else''s path');
select cp_test.check(cp_test.fails(format($q$select cp_test.post('G', 'x', %L)$q$, cp_test.path('H', 'A', 'F3'))) like '23514:%photo%', 'another group''s path');
select cp_test.check(cp_test.fails(format($q$select cp_test.post('G', 'x', %L, null, 5)$q$, cp_test.path('G', 'A', 'F3'))) like '23514%', 'size required');
select cp_test.check(cp_test.fails(format($q$select cp_test.post('G', 'x', %L, 0, 5)$q$, cp_test.path('G', 'A', 'F3'))) like '23514%', 'size positive');
select cp_test.check(cp_test.fails(format($q$select cp_test.post('G', 'again', %L)$q$, cp_test.path('G', 'A', 'F1'))) like '23505%', 'a photo is posted once');
insert into cp_test.vars select 'm3', cp_test.post('G', 'text', null, 5, 5);
select cp_test.check((select photo_width is null and photo_height is null from public.group_messages where id = cp_test.v('m3')), 'size without a photo is dropped');

-- ============================ read ============================
select cp_test.act('B');
select cp_test.check(cp_test.sees(cp_test.path('G', 'A', 'F1')) and cp_test.sees(cp_test.path('G', 'A', 'F2')), 'members see sent photos');
select cp_test.check((select photo_path = cp_test.path('G', 'A', 'F2') and photo_width = 900 and photo_height = 1600
  from public.get_group_messages(cp_test.id('G')) where id = cp_test.v('m2')), 'page returns the photo');
select cp_test.check(cp_test.rows(format($q$delete from storage.objects where name = %L$q$, cp_test.path('G', 'A', 'F1'))) = 0, 'others can''t remove a photo');
select cp_test.act('X');
select cp_test.check(not cp_test.sees(cp_test.path('G', 'A', 'F1')), 'outsiders don''t see photos');
select cp_test.act('P');
select cp_test.check(not cp_test.sees(cp_test.path('G', 'A', 'F1')), 'pending invitees don''t see photos');

-- ============================ push ============================
reset role;
select cp_test.check((select payload -> 'photo' = 'false'::jsonb and message_count = 3 from public.group_chat_push_queue
  where recipient_id = cp_test.id('B')), 'latest message (text) in the queue');
select cp_test.check((select x.body from public._render_chat_push('{"sender": "Ana Lee", "group_name": "G", "preview": "", "photo": true}', 1, 'en') x)
  = U&'Ana: \+01F4F7 Photo', 'photo preview (en)');
select cp_test.check((select x.body from public._render_chat_push('{"sender": "Ana Lee", "is_direct": true, "preview": "", "photo": true}', 1, 'ja') x)
  = U&'\+01F4F7 \5199\771F', 'photo preview (ja, direct)');
select cp_test.check((select x.body from public._render_chat_push('{"sender": "Ana Lee", "is_direct": true, "preview": "Lunch!", "photo": true}', 1, 'en') x)
  = 'Lunch!', 'the caption wins');
select cp_test.check((select x.body from public._render_chat_push('{"sender": "Ana Lee", "is_direct": true, "preview": ""}', 1, 'en') x) is null, 'nothing to show');

-- ============================ edit ============================
select cp_test.act('A');
update public.group_messages set body = '' where id = cp_test.v('m2');
select cp_test.check((select body = '' and edited_at is not null and photo_path is not null from public.group_messages where id = cp_test.v('m2')), 'caption removed, photo kept');
select cp_test.check(cp_test.fails(format('update public.group_messages set photo_path = null where id = %s', cp_test.v('m2'))) like '42501%', 'photo can''t be changed');

-- ============================ delete ============================
select * from public.delete_group_message(cp_test.v('m1'));
select cp_test.check((select deleted_at is not null and photo_path is null and photo_width is null from public.group_messages where id = cp_test.v('m1')), 'delete clears the photo');
select cp_test.check((select array_agg(path) from public.chat_photo_deletions) = array[cp_test.path('G', 'A', 'F1')], 'file noted for the author');
select cp_test.act('B');
select cp_test.check(not cp_test.sees(cp_test.path('G', 'A', 'F1')), 'a deleted message''s photo is hidden at once');
select cp_test.check((select count(*) from public.chat_photo_deletions) = 0, 'others don''t see the note');
select cp_test.act('A');
select cp_test.check(cp_test.rows(format($q$delete from storage.objects where name = %L$q$, cp_test.path('G', 'A', 'F2'))) = 0, 'a live photo can''t be removed');
select cp_test.check(cp_test.rows(format($q$delete from storage.objects where name = %L$q$, cp_test.path('G', 'A', 'F1'))) = 1, 'the author removes the file');
select cp_test.check(cp_test.rows('delete from public.chat_photo_deletions') = 1, 'and clears the note');

-- ============================ delete group ============================
select cp_test.act('B');
select cp_test.upload(cp_test.path('G', 'B', 'F4'));
select cp_test.post('G', '', cp_test.path('G', 'B', 'F4'));
select cp_test.act('A');
select public.delete_group(cp_test.id('G'));
select cp_test.check((select count(*) from public.chat_photo_deletions) = 2, 'group delete notes every member''s photos for the owner');
select cp_test.check(cp_test.rows($q$delete from storage.objects where bucket_id = 'chat-photos'$q$) = 2, 'the owner removes them');
select cp_test.act('B');
select cp_test.check((select count(*) from public.chat_photo_deletions) = 0, 'not noted for B');
reset role;

select 'chat_photos tests passed' as result;
rollback;
