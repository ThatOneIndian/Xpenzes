-- Made-up people and data for the local test backend. The three sign-ins are created by backend.sh
-- through the Auth API first, with these ids. Never put anything from production in here.
\set alex  '''aaaaaaaa-0000-4000-8000-000000000001'''
\set blair '''bbbbbbbb-0000-4000-8000-000000000002'''
\set casey '''cccccccc-0000-4000-8000-000000000003'''
\set trip  '''11111111-0000-4000-8000-000000000001'''

insert into public.profiles (id, username, full_name, home_currency) values
  (:alex::uuid,  'alex_local',  'Alex Local',  'USD'),
  (:blair::uuid, 'blair_local', 'Blair Local', 'USD'),
  (:casey::uuid, 'casey_local', 'Casey Local', 'USD');

insert into public.friends (user_id, friend_id, status) values
  (:alex::uuid, :blair::uuid, 'accepted'), (:blair::uuid, :alex::uuid, 'accepted'),
  (:alex::uuid, :casey::uuid, 'accepted'), (:casey::uuid, :alex::uuid, 'accepted');

insert into public.groups (id, name, description, created_by, invite_code) values
  (:trip::uuid, 'Local Trip', 'Shared test group', :alex::uuid, 'localtrip1');
insert into public.group_members (group_id, user_id, status) values
  (:trip::uuid, :alex::uuid, 'accepted'),
  (:trip::uuid, :blair::uuid, 'accepted'),
  (:trip::uuid, :casey::uuid, 'accepted');

-- Fixed rates, so converted amounts are the same in every run. No job refreshes them.
insert into public.fx_rates (currency, rate_to_usd) values
  ('USD', 1), ('EUR', 1.10), ('GBP', 1.25), ('JPY', 0.0065), ('TWD', 0.031)
on conflict (currency) do update set rate_to_usd = excluded.rate_to_usd, updated_at = now();

-- One expense, through the RPC like the apps do it: Alex paid 30.00, split three ways.
begin;
select set_config('request.jwt.claims',
  json_build_object('sub', :alex, 'role', 'authenticated')::text, true) \g /dev/null
set local role authenticated;
select public.create_expense_with_splits(
  jsonb_build_object('group_id', :trip, 'paid_by', :alex, 'description', 'Dinner',
    'amount', '30.00', 'currency', 'USD', 'exchange_rate_to_usd', '1', 'category', 'food'),
  jsonb_build_array(
    jsonb_build_object('user_id', :alex,  'amount_owed', '10.00'),
    jsonb_build_object('user_id', :blair, 'amount_owed', '10.00'),
    jsonb_build_object('user_id', :casey, 'amount_owed', '10.00'))) \g /dev/null
commit;

select cron.schedule('process-recurring-expenses', '0 6 * * *',
  'select public.process_recurring_expenses();') \g /dev/null
select cron.schedule('flush-group-chat-pushes', '* * * * *',
  'select public.flush_group_chat_pushes()') \g /dev/null
