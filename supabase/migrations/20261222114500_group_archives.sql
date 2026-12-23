-- Archive a group (specs/archive-group.md): a member hides a finished group from their own list.
--
--   group_archives   one row per archived group and person. Personal: only the owner of the row
--                    reads, adds or deletes it (RLS); no updates. Archiving needs an accepted
--                    membership in a normal (not direct) group. Leaving, being removed or the
--                    group being deleted clears it (cascade from group_members).
--
-- The only foreign key is to group_members, on purpose. With keys to groups or profiles as well,
-- PostgREST would treat this as a join table between them and group_members, and the shipped apps'
-- group_members -> groups(...) / profiles(...) selects would fail as ambiguous.
--
-- Nothing else reads it: balances, notifications, push and the activity log are unchanged.
-- ASCII only. Tests: tests/group_archives_test.sql.

create table if not exists public.group_archives (
  group_id uuid not null,
  user_id uuid not null default auth.uid(),
  archived_at timestamptz not null default now(),
  primary key (group_id, user_id),
  constraint group_archives_member_fkey foreign key (group_id, user_id)
    references public.group_members (group_id, user_id) on delete cascade
);
create index if not exists idx_group_archives_user on public.group_archives (user_id);

alter table public.group_archives enable row level security;

drop policy if exists "Users read own archived groups" on public.group_archives;
create policy "Users read own archived groups" on public.group_archives for select to authenticated
  using (user_id = (select auth.uid()));
drop policy if exists "Members archive a group for themselves" on public.group_archives;
create policy "Members archive a group for themselves" on public.group_archives for insert to authenticated
  with check (user_id = (select auth.uid())
              and public._is_group_member(group_id, (select auth.uid()))
              and not public._is_direct_group(group_id));
drop policy if exists "Users unarchive own groups" on public.group_archives;
create policy "Users unarchive own groups" on public.group_archives for delete to authenticated
  using (user_id = (select auth.uid()));

revoke all on public.group_archives from anon, authenticated;
grant select, delete on public.group_archives to authenticated;
grant insert (group_id, user_id) on public.group_archives to authenticated;
