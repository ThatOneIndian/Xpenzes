-- Runs before schema.sql: what the snapshot assumes the Supabase project already has.
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron;

-- Production's default grants on public: everything to the API roles, RLS does the filtering.
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('receipts', 'receipts', false, 5242880, array['image/jpeg'])
on conflict (id) do nothing;
