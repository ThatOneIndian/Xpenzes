-- Default currency per group (specs/group-currency.md).
--
--   1. groups.default_currency: the currency new expenses in the group start in. Not null,
--      default 'USD', so every existing group (and every group an older app version creates)
--      keeps today's behavior: new expenses start in USD.
--   2. CHECK: one of the supported currencies (specs/balances.md rule 1), upper case.
--   3. Column grant: the owner may now update default_currency too (RLS "Owner updates group"
--      already limits updates to the owner). Insert is unchanged: Supabase's default grant lets
--      the creator set it when creating the group.
--
-- Nothing else reads it: expenses keep their own currency, and changing the default never
-- touches existing expenses or recurring expenses.
--
-- ASCII only. Tests: tests/group_default_currency_test.sql.

alter table public.groups
  add column if not exists default_currency text not null default 'USD';

alter table public.groups drop constraint if exists groups_default_currency_valid;
alter table public.groups add constraint groups_default_currency_valid
  check (default_currency in ('USD', 'JPY', 'EUR', 'GBP', 'TWD'));

revoke update on public.groups from anon, authenticated;
grant update (name, description, invite_code, default_currency) on public.groups to authenticated;
