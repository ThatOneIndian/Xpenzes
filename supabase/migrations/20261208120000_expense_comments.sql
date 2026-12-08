-- Expense comments (specs/expense-comments.md).
-- Group members can comment on any expense in their group. New table public.expense_comments,
-- written directly through PostgREST and guarded by RLS plus a BEFORE trigger that trims and
-- validates the body and fills group_id / created_at / edited_at on the server.
-- Also adds notifications.kind and notifications.params (jsonb) so clients can localize
-- notification text; old rows keep null. A new comment notifies the expense's payer and everyone
-- with a share > 0 (not the author, not people who left the group, not deleted accounts); a
-- failure in that step never blocks the comment. Deleting a comment removes its notifications.
-- The table is added to the supabase_realtime publication. File is pure ASCII (ellipsis = chr(8230)).

alter table public.notifications
  add column if not exists kind text,
  add column if not exists params jsonb;

create table public.expense_comments (
  id bigint generated always as identity primary key,
  expense_id bigint not null references public.expenses(id) on delete cascade,
  group_id uuid not null references public.groups(id) on delete cascade,
  author_id uuid not null default auth.uid()
    constraint expense_comments_author_id_fkey references public.profiles(id),
  body text not null
    constraint expense_comments_body_length check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now(),
  edited_at timestamptz
);

create index idx_expense_comments_expense on public.expense_comments (expense_id, created_at);
create index idx_expense_comments_group on public.expense_comments (group_id);
create index idx_expense_comments_author on public.expense_comments (author_id);

-- Trims and validates the body; on insert takes group_id from the expense and requires the caller
-- to be an accepted member; on update keeps the identity columns and sets edited_at when the body changed.
create or replace function public.expense_comments_before_write()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_group uuid;
begin
  new.body := regexp_replace(coalesce(new.body, ''), '^[[:space:]]+|[[:space:]]+$', '', 'g');
  if new.body = '' then
    raise exception 'A comment can''t be empty' using errcode = '23514';
  end if;
  if char_length(new.body) > 1000 then
    raise exception 'Comments can be at most 1000 characters' using errcode = '23514';
  end if;

  if tg_op = 'INSERT' then
    select e.group_id into v_group from public.expenses e where e.id = new.expense_id;
    if v_group is null or not exists (
      select 1 from public.group_members m
      where m.group_id = v_group and m.user_id = auth.uid() and m.status = 'accepted'
    ) then
      raise exception 'You can only comment on expenses in your groups' using errcode = '42501';
    end if;
    new.group_id := v_group;
    new.created_at := now();
    new.edited_at := null;
  else
    new.expense_id := old.expense_id;
    new.group_id := old.group_id;
    new.author_id := old.author_id;
    new.created_at := old.created_at;
    new.edited_at := case when new.body is distinct from old.body then now() else old.edited_at end;
  end if;
  return new;
end;
$function$;

-- Notifies the payer and everyone with a share > 0. Never blocks the comment.
create or replace function public.notify_expense_comment()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_exp public.expenses;
  v_name text;
  v_group_name text;
  v_preview text;
  v_user uuid;
begin
  begin
    select * into v_exp from public.expenses where id = new.expense_id;
    if not found then
      return null;
    end if;
    select full_name into v_name from public.profiles where id = new.author_id;
    select name into v_group_name from public.groups where id = new.group_id;
    v_preview := regexp_replace(new.body, '[[:space:]]+', ' ', 'g');
    if char_length(v_preview) > 80 then
      v_preview := left(v_preview, 80) || chr(8230);
    end if;

    for v_user in
      select r.uid from (
        select v_exp.paid_by as uid
        union
        select s.user_id from public.expense_splits s
        where s.expenses_id = new.expense_id and s.amount_owed > 0
      ) r
      where r.uid is not null
        and r.uid <> new.author_id
        and exists (select 1 from public.group_members m
                    where m.group_id = new.group_id and m.user_id = r.uid and m.status = 'accepted')
        and exists (select 1 from auth.users u where u.id = r.uid and u.deleted_at is null)
    loop
      insert into public.notifications (user_id, sender_id, type, kind, message, group_id, params)
      values (
        v_user, new.author_id, 'comment', 'comment',
        format('%s commented on "%s": %s', coalesce(v_name, 'Someone'), coalesce(v_exp.description, ''), v_preview),
        new.group_id,
        jsonb_build_object(
          'sender', v_name,
          'sender_id', new.author_id,
          'expense_id', new.expense_id,
          'comment_id', new.id,
          'description', v_exp.description,
          'group_id', new.group_id,
          'group_name', v_group_name,
          'preview', v_preview)
      );
    end loop;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

-- Deleting a comment removes the notifications it created. Never blocks the delete.
create or replace function public.cleanup_expense_comment_notifications()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  begin
    delete from public.notifications
    where kind = 'comment' and group_id = old.group_id and params->>'comment_id' = old.id::text;
  exception when others then
    null;
  end;
  return null;
end;
$function$;

revoke execute on function public.expense_comments_before_write() from public, anon, authenticated;
revoke execute on function public.notify_expense_comment() from public, anon, authenticated;
revoke execute on function public.cleanup_expense_comment_notifications() from public, anon, authenticated;

create trigger expense_comments_before_write before insert or update on public.expense_comments
  for each row execute function public.expense_comments_before_write();
create trigger expense_comments_notify after insert on public.expense_comments
  for each row execute function public.notify_expense_comment();
create trigger expense_comments_cleanup_notifications after delete on public.expense_comments
  for each row execute function public.cleanup_expense_comment_notifications();

alter table public.expense_comments enable row level security;

create policy "Members read comments" on public.expense_comments for select to authenticated
  using (public._is_group_member(group_id, (select auth.uid())));
create policy "Members post own comments" on public.expense_comments for insert to authenticated
  with check (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
create policy "Authors edit own comments" on public.expense_comments for update to authenticated
  using (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())))
  with check (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));
create policy "Authors delete own comments" on public.expense_comments for delete to authenticated
  using (author_id = (select auth.uid()) and public._is_group_member(group_id, (select auth.uid())));

revoke all on public.expense_comments from anon, authenticated;
grant select, insert, delete on public.expense_comments to authenticated;
grant update (body) on public.expense_comments to authenticated;

do $do$
begin
  if not exists (select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'expense_comments') then
    alter publication supabase_realtime add table public.expense_comments;
  end if;
end
$do$;
