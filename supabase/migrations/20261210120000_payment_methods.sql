-- Pay links, "How to pay me" (specs/pay-links.md).
-- New table public.payment_methods: how a user likes to be paid (Venmo, Cash App, PayPal.me),
-- one row per kind per user, public handle only. Xpenzes never stores bank, routing, card or
-- bank-code data: there is deliberately no such column. The handle is stored normalized (trimmed,
-- no leading @ or $) and its shape per kind is enforced here as well as in the clients, through
-- the immutable helper public._payment_handle_ok (same regexes as shared/fixtures/payLinks.json).
-- RLS: a user reads and writes only their own rows (columns kind, handle, sort_order; user_id is
-- filled from auth.uid() and can never be set or changed by a client). Other people read them
-- only through public.get_payment_methods(target), which answers for the caller themself or for
-- someone who shares at least one group (both accepted members), never for deleted accounts.
-- Account deletion: delete_my_account anonymizes the profile instead of deleting it, so the
-- profiles FK cascade alone would not fire; the trigger profiles_clear_payment_methods removes the
-- rows when the profile is anonymized (and the RPC also skips deleted accounts). The FK still
-- cascades if a profile row is ever really deleted. File is pure ASCII.

-- Handle shape per kind, on the stored (normalized) handle:
--   venmo   5-30 of A-Z a-z 0-9 _ -
--   cashapp 1-20 of A-Z a-z 0-9, at least one letter
--   paypal  1-20 of A-Z a-z 0-9
create or replace function public._payment_handle_ok(p_kind text, p_handle text)
returns boolean
language sql
immutable
set search_path to ''
as $function$
  select case p_kind
    when 'venmo' then p_handle ~ '^[A-Za-z0-9_-]{5,30}$'
    when 'cashapp' then p_handle ~ '^[A-Za-z0-9]{1,20}$' and p_handle ~ '[A-Za-z]'
    when 'paypal' then p_handle ~ '^[A-Za-z0-9]{1,20}$'
    else false
  end;
$function$;

revoke all on function public._payment_handle_ok(text, text) from public, anon;
grant execute on function public._payment_handle_ok(text, text) to authenticated;

create table public.payment_methods (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  kind text not null
    constraint payment_methods_kind_valid check (kind in ('venmo', 'cashapp', 'paypal')),
  handle text not null,
  sort_order int not null default 0
    constraint payment_methods_sort_order_valid check (sort_order >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint payment_methods_user_kind_key unique (user_id, kind),
  constraint payment_methods_handle_valid check (public._payment_handle_ok(kind, handle))
);

-- BEFORE UPDATE: stamps updated_at and keeps the identity columns.
create or replace function public.payment_methods_before_update()
returns trigger
language plpgsql
set search_path to ''
as $function$
begin
  new.id := old.id;
  new.user_id := old.user_id;
  new.created_at := old.created_at;
  new.updated_at := now();
  return new;
end;
$function$;

revoke all on function public.payment_methods_before_update() from public, anon, authenticated;

create trigger payment_methods_before_update
  before update on public.payment_methods
  for each row execute function public.payment_methods_before_update();

-- Account deletion anonymizes the profile (full_name = 'Deleted user', username = null) and never
-- deletes the row, so clear the payment methods at that moment.
create or replace function public._clear_payment_methods_on_delete()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  delete from public.payment_methods where user_id = new.id;
  return new;
end;
$function$;

revoke all on function public._clear_payment_methods_on_delete() from public, anon, authenticated;

create trigger profiles_clear_payment_methods
  after update of full_name, username on public.profiles
  for each row
  when (new.full_name = 'Deleted user' and new.username is null
        and (old.full_name is distinct from new.full_name or old.username is not null))
  execute function public._clear_payment_methods_on_delete();

alter table public.payment_methods enable row level security;

create policy "Users read own payment methods" on public.payment_methods for select to authenticated
  using (user_id = (select auth.uid()));
create policy "Users add own payment methods" on public.payment_methods for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy "Users edit own payment methods" on public.payment_methods for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Users remove own payment methods" on public.payment_methods for delete to authenticated
  using (user_id = (select auth.uid()));

-- Minimal grants: anon none; authenticated may insert kind / handle / sort_order (user_id comes
-- from the default auth.uid()) and update handle / sort_order only.
revoke all on public.payment_methods from public, anon, authenticated;
grant select, delete on public.payment_methods to authenticated;
grant insert (kind, handle, sort_order) on public.payment_methods to authenticated;
grant update (handle, sort_order) on public.payment_methods to authenticated;

-- The caller's own methods, or those of someone who shares an accepted group with the caller.
-- Nothing for a signed-out caller, a stranger, a pending invitee, a former member or a deleted
-- account. Direct ("You & X") groups count like any other.
create or replace function public.get_payment_methods(target uuid)
returns table (kind text, handle text, sort_order int)
language sql
stable
security definer
set search_path to ''
as $function$
  select pm.kind, pm.handle, pm.sort_order
  from public.payment_methods pm
  where auth.uid() is not null
    and target is not null
    and pm.user_id = target
    and not exists (select 1 from auth.users u where u.id = target and u.deleted_at is not null)
    and (
      target = auth.uid()
      or exists (
        select 1 from public.group_members gm
        where gm.user_id = target and gm.status = 'accepted'
          and public._is_group_member(gm.group_id, auth.uid())
      )
    )
  order by pm.sort_order, pm.kind;
$function$;

revoke all on function public.get_payment_methods(uuid) from public, anon;
grant execute on function public.get_payment_methods(uuid) to authenticated;
