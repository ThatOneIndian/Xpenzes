-- Photos in group chat (specs/chat-photos.md).
--
-- * group_messages.photo_path / photo_width / photo_height: one photo per message, with an optional
--   caption (body may be empty when there is a photo). The path is <group_id>/<author_id>/<uuid>.jpg
--   in the new private bucket chat-photos; the BEFORE trigger rejects any other path, keeps the photo
--   on edits and clears it on a soft delete.
-- * chat_photo_deletions: files whose message or group is gone. The user listed removes them through
--   the Storage API (their app, best effort) and then deletes the row.
-- * Storage policies: a member uploads into their own folder; members read a photo while a live
--   message shows it, so deleting the message hides the file at once.
-- * get_group_messages returns the photo columns (dropped and recreated: new return type).
-- * Chat pushes: a photo without a caption previews as a camera emoji and the localized "Photo".
-- File is pure ASCII.
--
-- Test: tests/chat_photos_test.sql

-- ============================ bucket ============================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('chat-photos', 'chat-photos', false, 5242880, array['image/jpeg'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- ============================ columns ============================

alter table public.group_messages
  add column if not exists photo_path text,
  add column if not exists photo_width int,
  add column if not exists photo_height int;

alter table public.group_messages drop constraint if exists group_messages_body_valid;
alter table public.group_messages add constraint group_messages_body_valid check (
  (deleted_at is null and char_length(body) between (case when photo_path is null then 1 else 0 end) and 2000)
  or (deleted_at is not null and body = '')
);
alter table public.group_messages drop constraint if exists group_messages_photo_valid;
alter table public.group_messages add constraint group_messages_photo_valid check (
  (photo_path is null and photo_width is null and photo_height is null)
  or (deleted_at is null and photo_path is not null
      and photo_width is not null and photo_width between 1 and 10000
      and photo_height is not null and photo_height between 1 and 10000)
);
-- One message per file: a retry after a lost response can't post twice, and removing a message's
-- file never breaks another message.
create unique index if not exists group_messages_photo_path_key
  on public.group_messages (photo_path) where photo_path is not null;

-- ============================ files to remove ============================

create table if not exists public.chat_photo_deletions (
  path text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index if not exists idx_chat_photo_deletions_user on public.chat_photo_deletions (user_id);
alter table public.chat_photo_deletions enable row level security;
drop policy if exists "Users read own photo deletions" on public.chat_photo_deletions;
create policy "Users read own photo deletions" on public.chat_photo_deletions for select to authenticated
  using (user_id = (select auth.uid()));
drop policy if exists "Users clear own photo deletions" on public.chat_photo_deletions;
create policy "Users clear own photo deletions" on public.chat_photo_deletions for delete to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.chat_photo_deletions from anon, authenticated;
grant select, delete on public.chat_photo_deletions to authenticated;

-- BEFORE DELETE on groups (delete_group, or delete_my_account removing an empty group): the messages
-- cascade, so note their photos for the caller first. Never blocks the delete.
create or replace function public.groups_note_chat_photos()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is not null then
    begin
      insert into public.chat_photo_deletions (path, user_id)
      select m.photo_path, auth.uid() from public.group_messages m
      where m.group_id = old.id and m.photo_path is not null
      on conflict (path) do update set user_id = excluded.user_id;
    exception when others then
      null;
    end;
  end if;
  return old;
end;
$function$;
revoke execute on function public.groups_note_chat_photos() from public, anon, authenticated;
drop trigger if exists groups_note_chat_photos on public.groups;
create trigger groups_note_chat_photos before delete on public.groups
  for each row execute function public.groups_note_chat_photos();

-- ============================ storage policies ============================

-- Used by the Storage policies, so callable by signed-in users; both answer only for the caller.
create or replace function public._may_remove_chat_photo(p_path text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (select 1 from public.chat_photo_deletions d
                 where d.path = p_path and d.user_id = (select auth.uid()));
$function$;

-- A photo is readable by the group's members while a live message shows it, and by its uploader
-- while they are a member (Storage reads the row back on upload). Storage deletes need the row
-- visible too, hence the last branch.
create or replace function public._may_read_chat_photo(p_path text)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (select 1 from public.group_messages m
                 where m.photo_path = p_path and m.deleted_at is null
                   and public._is_group_member(m.group_id, (select auth.uid())))
      or exists (select 1 from public.group_members gm
                 where gm.group_id::text = split_part(p_path, '/', 1)
                   and gm.user_id::text = split_part(p_path, '/', 2)
                   and gm.user_id = (select auth.uid()) and gm.status = 'accepted')
      or public._may_remove_chat_photo(p_path);
$function$;

revoke execute on function public._may_remove_chat_photo(text) from public, anon;
grant execute on function public._may_remove_chat_photo(text) to authenticated;
revoke execute on function public._may_read_chat_photo(text) from public, anon;
grant execute on function public._may_read_chat_photo(text) to authenticated;

drop policy if exists "Members read chat photos" on storage.objects;
create policy "Members read chat photos" on storage.objects for select to authenticated
  using (bucket_id = 'chat-photos' and public._may_read_chat_photo(name));
drop policy if exists "Members upload own chat photos" on storage.objects;
create policy "Members upload own chat photos" on storage.objects for insert to authenticated
  with check (
    bucket_id = 'chat-photos'
    and name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$'
    and (storage.foldername(name))[2] = (select auth.uid())::text
    and exists (select 1 from public.group_members gm
                where gm.group_id::text = (storage.foldername(objects.name))[1]
                  and gm.user_id = (select auth.uid()) and gm.status = 'accepted')
  );
drop policy if exists "Users remove noted chat photos" on storage.objects;
create policy "Users remove noted chat photos" on storage.objects for delete to authenticated
  using (bucket_id = 'chat-photos' and public._may_remove_chat_photo(name));

-- ============================ message trigger ============================

-- Unchanged from 20261208130000 except the photo rules (chat-photos.md rules 3, 6, 7).
create or replace function public.group_messages_before_write()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  -- Trim set (spec rule 2), spelled out so it doesn't depend on the database locale: Unicode
  -- White_Space (TAB LF VT FF CR, space, U+0085, U+00A0, U+1680, U+2000-U+200A, U+2028, U+2029,
  -- U+202F, U+205F, U+3000) plus the invisible U+200B, U+200C, U+200D, U+2060, U+FEFF.
  v_trim text := (select '[' || string_agg(chr(c), '' order by c) || ']'
                  from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                    8197, 8198, 8199, 8200, 8201, 8202, 8203, 8204, 8205, 8232, 8233,
                                    8239, 8287, 8288, 12288, 65279]) c);
begin
  if tg_op = 'INSERT' then
    if auth.uid() is null or not exists (
      select 1 from public.group_members m
      where m.group_id = new.group_id and m.user_id = auth.uid() and m.status = 'accepted'
    ) then
      raise exception 'You can only post in your groups' using errcode = '42501';
    end if;
    new.author_id := auth.uid();
    new.created_at := now();
    new.edited_at := null;
    new.deleted_at := null;

    -- Rate limit: at most 20 messages per user per rolling 60 seconds across all groups
    -- (soft-deleted ones count). The lock serializes concurrent sends of one author.
    perform pg_advisory_xact_lock(hashtextextended('group_messages_rate:' || new.author_id::text, 0));
    if (select count(*) from public.group_messages m
        where m.author_id = new.author_id and m.created_at > now() - interval '60 seconds') >= 20 then
      raise exception 'You''re sending messages too fast' using errcode = 'GC429';
    end if;

    new.body := regexp_replace(coalesce(new.body, ''), '^' || v_trim || '+|' || v_trim || '+$', '', 'g');
    if new.photo_path is null then
      new.photo_width := null;
      new.photo_height := null;
      if new.body = '' then
        raise exception 'A message can''t be empty' using errcode = '23514';
      end if;
    elsif new.photo_path !~ ('^' || new.group_id::text || '/' || new.author_id::text
        || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$') then
      -- Only a photo the author uploaded to this group's folder: never someone else's file.
      raise exception 'That photo can''t be sent here' using errcode = '23514';
    end if;
    if char_length(new.body) > 2000 then
      raise exception 'Messages can be at most 2000 characters' using errcode = '23514';
    end if;
  else
    if old.deleted_at is not null then
      raise exception 'This message was deleted' using errcode = '23514';
    end if;
    new.id := old.id;
    new.group_id := old.group_id;
    new.author_id := old.author_id;
    new.created_at := old.created_at;
    if new.deleted_at is not null then
      new.deleted_at := now();
      new.body := '';
      new.edited_at := old.edited_at;
      if old.photo_path is not null then
        -- The author's app removes the file (Storage has no SQL delete); nobody can read it from now on.
        insert into public.chat_photo_deletions (path, user_id) values (old.photo_path, old.author_id)
        on conflict (path) do nothing;
      end if;
      new.photo_path := null;
      new.photo_width := null;
      new.photo_height := null;
    else
      new.body := regexp_replace(coalesce(new.body, ''), '^' || v_trim || '+|' || v_trim || '+$', '', 'g');
      -- The photo of a message never changes; its caption may be edited or removed.
      new.photo_path := old.photo_path;
      new.photo_width := old.photo_width;
      new.photo_height := old.photo_height;
      if new.body = '' and new.photo_path is null then
        raise exception 'A message can''t be empty' using errcode = '23514';
      end if;
      if char_length(new.body) > 2000 then
        raise exception 'Messages can be at most 2000 characters' using errcode = '23514';
      end if;
      new.edited_at := case when new.body is distinct from old.body then now() else old.edited_at end;
    end if;
  end if;
  return new;
end;
$function$;

-- ============================ get_group_messages ============================

-- Unchanged from 20261215170000 except the three photo columns.
drop function if exists public.get_group_messages(uuid, bigint, int);
create function public.get_group_messages(
  p_group_id uuid, p_before_id bigint default null, p_limit int default 50)
returns table (id bigint, group_id uuid, author_id uuid, author_name text, body text,
               created_at timestamptz, edited_at timestamptz, deleted_at timestamptz,
               mentions uuid[], reactions jsonb,
               photo_path text, photo_width int, photo_height int)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_ref_created timestamptz;
  v_ref_id bigint;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if not public._is_group_member(p_group_id, v_me) then
    raise exception 'You can only read your groups'' chats' using errcode = '42501';
  end if;
  if p_before_id is not null then
    select m.created_at, m.id into v_ref_created, v_ref_id
    from public.group_messages m where m.id = p_before_id and m.group_id = p_group_id;
    if not found then
      return;
    end if;
  end if;
  return query
    select m.id, m.group_id, m.author_id, p.full_name, m.body, m.created_at, m.edited_at, m.deleted_at,
           m.mentions,
           coalesce((select jsonb_agg(jsonb_build_object('user_id', r.user_id, 'emoji', r.emoji)
                                      order by r.created_at, r.user_id, r.emoji)
                     from public.group_message_reactions r where r.message_id = m.id), '[]'::jsonb),
           m.photo_path, m.photo_width, m.photo_height
    from public.group_messages m
    left join public.profiles p on p.id = m.author_id
    where m.group_id = p_group_id
      and (p_before_id is null or (m.created_at, m.id) < (v_ref_created, v_ref_id))
    order by m.created_at desc, m.id desc
    limit greatest(1, least(coalesce(p_limit, 50), 100));
end;
$function$;

revoke execute on function public.get_group_messages(uuid, bigint, int) from public, anon;
grant execute on function public.get_group_messages(uuid, bigint, int) to authenticated;

-- ============================ pushes ============================

-- "Photo" for the push text (keys and other rows: supabase/scripts/gen_notification_strings.py).
insert into public.notification_strings (key, locale, value) values
  ('Photo', 'ja', U&'\5199\771F'),
  ('Photo', 'zh-Hans', U&'\7167\7247'),
  ('Photo', 'zh-Hant', U&'\7167\7247')
on conflict (key, locale) do update set value = excluded.value;

-- Unchanged from 20261215170000 except the payload's "photo" flag.
create or replace function public.group_messages_queue_push()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_name text;
  v_group_name text;
  v_is_direct boolean;
  v_preview text;
begin
  begin
    select full_name into v_name from public.profiles where id = new.author_id;
    select g.name, g.is_direct into v_group_name, v_is_direct from public.groups g where g.id = new.group_id;
    v_preview := public._group_chat_preview(new.body);

    insert into public.group_chat_push_queue as q
      (recipient_id, group_id, message_count, first_message_id, last_message_id, payload)
    select m.user_id, new.group_id, 1, new.id, new.id,
           jsonb_build_object(
             'kind', 'chat_message',
             'group_id', new.group_id,
             'group_name', v_group_name,
             'is_direct', coalesce(v_is_direct, false),
             'sender', v_name,
             'sender_id', new.author_id,
             'message_id', new.id,
             'preview', v_preview,
             'photo', new.photo_path is not null,
             'count', 1)
    from public.group_members m
    where m.group_id = new.group_id
      and m.status = 'accepted'
      and m.user_id <> new.author_id
      and not (m.user_id = any(coalesce(new.mentions, '{}')))
      and not exists (select 1 from public.group_chat_reads r
                      where r.group_id = m.group_id and r.user_id = m.user_id
                        and (r.muted or r.chat_open_until > now()))
      and exists (select 1 from auth.users u where u.id = m.user_id and u.deleted_at is null)
    on conflict (recipient_id, group_id) do update
      set message_count = q.message_count + 1,
          last_message_id = excluded.last_message_id,
          payload = jsonb_set(excluded.payload, '{count}', to_jsonb(q.message_count + 1)),
          updated_at = now();
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- Unchanged from 20261208130000 except the fallback payload's "photo" flag.
create or replace function public.delete_group_message(p_message_id bigint)
returns setof public.group_messages
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_me uuid := auth.uid();
  v_msg public.group_messages;
  v_prev public.group_messages;
  v_q public.group_chat_push_queue;
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  select * into v_msg from public.group_messages m where m.id = p_message_id;
  if not found or v_msg.author_id <> v_me or not public._is_group_member(v_msg.group_id, v_me) then
    raise exception 'You can only delete your own messages' using errcode = '42501';
  end if;
  if v_msg.deleted_at is null then
    update public.group_messages set deleted_at = now() where id = p_message_id;
    -- Pending pushes whose preview is this message: drop the ones that announce only it; the
    -- others fall back to the newest earlier message of the burst (someone else's, not deleted),
    -- or are dropped when there is none. Deleted text must never be pushed.
    for v_q in
      select * from public.group_chat_push_queue q
      where q.group_id = v_msg.group_id and q.last_message_id = p_message_id
    loop
      select m.* into v_prev from public.group_messages m
      where m.group_id = v_msg.group_id and m.deleted_at is null
        and m.author_id <> v_q.recipient_id
        and m.id >= v_q.first_message_id and m.id < p_message_id
      order by m.created_at desc, m.id desc
      limit 1;
      if v_q.message_count <= 1 or v_prev.id is null then
        delete from public.group_chat_push_queue q
        where q.recipient_id = v_q.recipient_id and q.group_id = v_q.group_id;
      else
        update public.group_chat_push_queue q
        set message_count = v_q.message_count - 1,
            last_message_id = v_prev.id,
            payload = v_q.payload || jsonb_build_object(
              'sender', (select p.full_name from public.profiles p where p.id = v_prev.author_id),
              'sender_id', v_prev.author_id,
              'message_id', v_prev.id,
              'preview', public._group_chat_preview(v_prev.body),
              'photo', v_prev.photo_path is not null,
              'count', v_q.message_count - 1),
            updated_at = now()
        where q.recipient_id = v_q.recipient_id and q.group_id = v_q.group_id;
      end if;
      v_prev := null;
    end loop;
  end if;
  return query select * from public.group_messages m where m.id = p_message_id;
end;
$function$;

-- Unchanged from 20261210140000 except the preview of a photo without a caption.
create or replace function public._render_chat_push(p_payload jsonb, p_count int, p_locale text,
  out title text, out body text)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_loc text := case when p_locale in ('ja', 'zh-Hans', 'zh-Hant') then p_locale else 'en' end;
  v_ws text := (select string_agg(chr(c), '' order by c)
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
  v_name text;
  v_who text;
  v_group text;
  v_preview text;
  v_direct boolean;
begin
  title := null;
  body := null;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    return;
  end if;
  if jsonb_typeof(p_payload -> 'preview') = 'string' then v_preview := p_payload ->> 'preview'; end if;
  if coalesce(v_preview, '') = '' and p_payload -> 'photo' = 'true'::jsonb then
    v_preview := U&'\+01F4F7 ' || public._l10n('Photo', v_loc);  -- a photo without a caption
  end if;
  if v_preview is null or v_preview = '' then
    return;
  end if;
  if jsonb_typeof(p_payload -> 'sender') = 'string' then v_name := p_payload ->> 'sender'; end if;
  if v_name = 'Deleted user' then
    v_who := public._l10n('Deleted user', v_loc);
  else
    v_who := substring(v_name from '[^' || v_ws || ']+');
    if v_who is null then
      v_who := public._l10n('Someone', v_loc);
    end if;
  end if;
  if jsonb_typeof(p_payload -> 'group_name') = 'string' then v_group := p_payload ->> 'group_name'; end if;
  v_direct := coalesce(p_payload -> 'is_direct' = 'true'::jsonb, false);

  if v_direct then
    title := v_who;
    body := v_preview;
  else
    title := coalesce(nullif(v_group, ''), 'Xpenzes')
             || case when coalesce(p_count, 1) > 1 then ' (' || p_count || ')' else '' end;
    body := v_who || ': ' || v_preview;
  end if;
end;
$function$;

revoke all on function public._render_chat_push(jsonb, int, text) from public, anon, authenticated;
