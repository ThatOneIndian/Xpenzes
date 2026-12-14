-- Tests for migrations/20261214120000_pending_expenses.sql (specs/pending-expenses.md).
-- One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh \
--     supabase/tests/pending_expenses_test.sql:supabase/migrations/20261214120000_pending_expenses.sql
--
-- Cast: A owns G; B, C and M are members (member order A, B, C). A adds a pending ¥12000 car
-- rental paid by A, split 4000 / 4000 / 4000, then finalizes it at ¥13201 (4401 / 4400 / 4400).

begin;

-- >>> MIGRATION <<<

create schema pe_test;
create table pe_test.ids (k text primary key, v uuid);
insert into pe_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'C', 'M', 'X', 'G']) k;
create table pe_test.saved (k text primary key, id bigint);
create function pe_test.id(p text) returns uuid language sql stable as $$ select v from pe_test.ids where k = p $$;
create function pe_test.eid(p text) returns bigint language sql stable as $$ select id from pe_test.saved where k = p $$;
create function pe_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pe_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pe_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function pe_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'PENDING EXPENSES TEST FAILED: %', what; end if; end $$;
-- Runs a statement as the current role; returns null on success, else the error message.
create function pe_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlerrm; end $$;
create function pe_test.splits(a numeric, b numeric, c numeric) returns jsonb language sql stable as $$
  select jsonb_build_array(jsonb_build_object('user_id', pe_test.id('A'), 'amount_owed', a::text),
                           jsonb_build_object('user_id', pe_test.id('B'), 'amount_owed', b::text),
                           jsonb_build_object('user_id', pe_test.id('C'), 'amount_owed', c::text)) $$;
create function pe_test.add(p_key text, p_desc text, p_amount numeric, p_currency text, p_rate numeric,
                            p_pending boolean, p_splits jsonb, p_payer text default 'A') returns void
language plpgsql as $$
begin
  insert into pe_test.saved select p_key, (public.create_expense_with_splits(
    jsonb_build_object('group_id', pe_test.id('G'), 'paid_by', pe_test.id(p_payer), 'description', p_desc,
                       'amount', p_amount::text, 'currency', p_currency, 'exchange_rate_to_usd', p_rate::text,
                       'is_pending', p_pending),
    p_splits) ->> 'id')::bigint;
end $$;
create function pe_test.finalize(p_key text, p_amount numeric, p_rate numeric, p_splits jsonb) returns jsonb
language sql as $$
  select public.finalize_expense(pe_test.eid(p_key),
    jsonb_build_object('amount', p_amount::text, 'exchange_rate_to_usd', p_rate::text), p_splits) $$;
-- Open debt between two people in G, in that currency (null if none).
create function pe_test.debt(p_debtor text, p_creditor text) returns text language sql stable as $$
  select d.amount from public.get_pair_debts(array[pe_test.id('G')]) d
  where d.debtor_id = pe_test.id(p_debtor) and d.creditor_id = pe_test.id(p_creditor) $$;
grant usage on schema pe_test to authenticated;
grant select, insert on all tables in schema pe_test to authenticated;
grant execute on all functions in schema pe_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-pe-' || substr(v::text, 1, 8) || '@example.invalid' from pe_test.ids where k <> 'G';
insert into public.profiles (id, full_name) select v, 'Pe ' || k from pe_test.ids where k <> 'G';
insert into public.groups (id, name, created_by) values (pe_test.id('G'), 'Tokyo trip', pe_test.id('A'));
insert into public.group_members (group_id, user_id, status)
  select pe_test.id('G'), v, 'accepted' from pe_test.ids where k in ('A', 'B', 'C', 'M');

-- ---------------------------------------------------------------- create
select pe_test.act('A');
select pe_test.add('car', 'Car rental', 12000, 'JPY', 0.0065, true, pe_test.splits(4000, 4000, 4000));
select pe_test.check(pe_test.fails($q$select public.create_expense_with_splits(
  jsonb_build_object('group_id', pe_test.id('G'), 'paid_by', pe_test.id('A'), 'description', 'x', 'amount', '10',
                     'currency', 'USD', 'exchange_rate_to_usd', '1', 'is_pending', true),
  jsonb_build_array(jsonb_build_object('user_id', pe_test.id('B'), 'amount_owed', '10')), 'weekly')$q$)
  = 'A pending expense can''t repeat', 'pending + repeat rejected');
select pe_test.check(pe_test.fails($q$select public.create_expense_with_splits(
  jsonb_build_object('group_id', pe_test.id('G'), 'paid_by', pe_test.id('B'), 'description', 'settle', 'amount', '10',
                     'currency', 'USD', 'exchange_rate_to_usd', '1', 'category', 'settlement', 'is_pending', true),
  jsonb_build_array(jsonb_build_object('user_id', pe_test.id('A'), 'amount_owed', '10')))$q$)
  = 'A settlement can''t be pending', 'pending settlement rejected');
-- An old build (no is_pending) makes an ordinary expense.
select pe_test.add('lunch', 'Lunch', 30, 'USD', 1, null, pe_test.splits(10, 10, 10), 'B');
reset role;

select pe_test.check((select is_pending and quoted_amount = 12000 and finalized_at is null
                      from public.expenses where id = pe_test.eid('car')), 'car rental saved pending with its quote');
select pe_test.check((select not is_pending and quoted_amount is null from public.expenses where id = pe_test.eid('lunch')),
                     'missing is_pending = ordinary expense');
select pe_test.check((select count(*) from public.notifications where (params ->> 'expense_id')::bigint = pe_test.eid('car')
                      and kind = 'expense_pending_added') = 2, 'B and C told about the pending expense');
select pe_test.check((select message from public.notifications where (params ->> 'expense_id')::bigint = pe_test.eid('car')
                      and user_id = pe_test.id('B'))
                     = 'Pe A added "Car rental" (pending) ' || chr(8212) || ' your share will be about 4000 JPY',
                     'pending English message');
select pe_test.check((select r.body from public.render_notification('expense_pending_added',
                       (select params from public.notifications where (params ->> 'expense_id')::bigint = pe_test.eid('car')
                        and user_id = pe_test.id('B')), 'en') r)
                     = 'Pe added "Car rental" (pending) ' || chr(8212) || ' your share will be about ' || chr(165) || '4000',
                     'pending rendered');
select pe_test.check((select r.title from public.render_notification('expense_pending_added',
                       '{"sender":"Pe A","description":"x","amount":"4000","currency":"JPY"}', 'ja') r)
                     = (select value from public.notification_strings where key = 'New Expense' and locale = 'ja'),
                     'pending title in ja');

-- ---------------------------------------------------------------- balances skip pending
select pe_test.act('B');
select pe_test.check(pe_test.debt('B', 'A') is null, 'B owes A nothing while pending');
select pe_test.check(pe_test.debt('A', 'B') = '10.00', 'A owes B for lunch only');
select pe_test.check((select count(*) from public.get_pair_breakdown(pe_test.id('G'), pe_test.id('B'), pe_test.id('A'))) = 1,
                     'breakdown skips pending');
reset role;

-- ---------------------------------------------------------------- edit while pending
select pe_test.act('A');
select public.update_expense_with_splits(pe_test.eid('car'),
  jsonb_build_object('paid_by', pe_test.id('A'), 'description', 'Car rental', 'amount', '12600', 'currency', 'JPY',
                     'exchange_rate_to_usd', '0.0065', 'is_pending', false),
  pe_test.splits(4200, 4200, 4200));
reset role;
select pe_test.check((select is_pending and quoted_amount = 12600 from public.expenses where id = pe_test.eid('car')),
                     'edit keeps it pending (is_pending ignored) and moves the quote');
select pe_test.act('A');
select public.update_expense_with_splits(pe_test.eid('car'),
  jsonb_build_object('paid_by', pe_test.id('A'), 'description', 'Car rental', 'amount', '12000', 'currency', 'JPY',
                     'exchange_rate_to_usd', '0.0065'),
  pe_test.splits(4000, 4000, 4000));
reset role;

-- ---------------------------------------------------------------- finalize: rejections
select pe_test.act('M');
select pe_test.check(pe_test.fails($q$select pe_test.finalize('car', 13201, 0.0067, pe_test.splits(4401, 4400, 4400))$q$)
                     like 'Only the person who added it%', 'plain member cannot finalize');
reset role;
select pe_test.act('A');
select pe_test.check(pe_test.fails($q$select pe_test.finalize('car', 13201, 0.0067,
  jsonb_build_array(jsonb_build_object('user_id', pe_test.id('A'), 'amount_owed', '6601'),
                    jsonb_build_object('user_id', pe_test.id('M'), 'amount_owed', '6600')))$q$)
                     = 'Finalizing can''t change who''s in the split', 'changed people rejected');
select pe_test.check(pe_test.fails($q$select pe_test.finalize('car', 13201, 0.0067,
  jsonb_build_array(jsonb_build_object('user_id', pe_test.id('A'), 'amount_owed', '6601'),
                    jsonb_build_object('user_id', pe_test.id('B'), 'amount_owed', '6600')))$q$)
                     = 'Finalizing can''t change who''s in the split', 'dropped person rejected');
select pe_test.check(pe_test.fails($q$select pe_test.finalize('car', 13201, 0.0067, pe_test.splits(4401, 4400, 4399))$q$)
                     like 'Splits % do not add up%', 'splits one yen short rejected');
select pe_test.check(pe_test.fails($q$select pe_test.finalize('car', 13201, 0.000379, pe_test.splits(4401, 4400, 4400))$q$)
                     = 'That conversion looks off. Check the charged amount.', 'implausible rate rejected');
select pe_test.check(pe_test.fails($q$select pe_test.finalize('car', 0.4, 0.0067, pe_test.splits(0.4, 0, 0))$q$)
                     = 'The amount must be at least one minor unit', 'below one yen rejected');
reset role;
select pe_test.act('B');
select pe_test.check(pe_test.fails($q$select pe_test.finalize('lunch', 30, 1, pe_test.splits(10, 10, 10))$q$)
                     = 'This expense is already final', 'ordinary expense cannot be finalized');
reset role;
select pe_test.check((select is_pending and amount = 12000 from public.expenses where id = pe_test.eid('car')),
                     'rejections changed nothing');

-- ---------------------------------------------------------------- finalize
select pe_test.act('A');
select pe_test.finalize('car', 13201, 0.006701765017801681690781001439284903, pe_test.splits(4401, 4400, 4400));
reset role;
select pe_test.check((select not is_pending and amount = 13201 and quoted_amount = 12000
                             and exchange_rate_to_usd = 0.006701765017801681690781001439284903
                             and finalized_by = pe_test.id('A') and finalized_at is not null
                      from public.expenses where id = pe_test.eid('car')), 'finalized row');
select pe_test.check((select string_agg(amount_owed::text, '/' order by amount_owed desc) from public.expense_splits
                      where expenses_id = pe_test.eid('car')) = '4401/4400/4400', 'new shares saved');
select pe_test.act('B');
select pe_test.check((select d.currency is null and d.amount = '19.49' from public.get_pair_debts(array[pe_test.id('G')]) d
                      where d.debtor_id = pe_test.id('B') and d.creditor_id = pe_test.id('A')),
                     'B now owes A 4400 yen less the $10 lunch, combined in USD');
select pe_test.check((select breakdown ->> 'JPY' from public.get_pair_debts(array[pe_test.id('G')])
                      where debtor_id = pe_test.id('B') and creditor_id = pe_test.id('A')) = '4400', 'B owes A 4400 yen');
reset role;
select pe_test.check((select count(*) from public.notifications where kind = 'expense_finalized') = 2,
                     'B and C told, not A');
select pe_test.check((select message from public.notifications where kind = 'expense_finalized' and user_id = pe_test.id('C'))
                     = 'Pe A finalized "Car rental" ' || chr(8212) || ' your share is 4400 JPY (quoted 4000 JPY)',
                     'finalized English message');
select pe_test.check((select params ->> 'old_amount' || '/' || (params ->> 'amount') from public.notifications
                      where kind = 'expense_finalized' and user_id = pe_test.id('B')) = '4000/4400', 'finalized params');
select pe_test.check((select r.title || '|' || r.body from public.render_notification('expense_finalized',
                       (select params from public.notifications where kind = 'expense_finalized' and user_id = pe_test.id('B')), 'en') r)
                     = 'Expense Finalized|Pe finalized "Car rental" ' || chr(8212) || ' your share is ' || chr(165) || '4400 (quoted '
                       || chr(165) || '4000)', 'finalized rendered with the quote');
select pe_test.check((select r.body from public.render_notification('expense_finalized',
                       '{"sender":"Pe A","description":"Car","amount":"4000","old_amount":"4000","currency":"JPY"}', 'en') r)
                     = 'Pe finalized "Car" ' || chr(8212) || ' your share is ' || chr(165) || '4000', 'unchanged share: no quote');
select pe_test.check((select r.body from public.render_notification('expense_finalized',
                       '{"sender":"Pe A","description":"Car","amount":"4400","old_amount":"4000","currency":"JPY"}', 'zh-Hant') r)
                     like 'Pe %4400%4000%', 'finalized rendered in zh-Hant');
select pe_test.check((select count(*) from public.notification_strings) = 17 * 3, '17 keys x 3 locales seeded');

-- One-way.
select pe_test.act('A');
select pe_test.check(pe_test.fails($q$select pe_test.finalize('car', 13201, 0.0067, pe_test.splits(4401, 4400, 4400))$q$)
                     = 'This expense is already final', 'second finalize rejected');
select public.update_expense_with_splits(pe_test.eid('car'),
  jsonb_build_object('paid_by', pe_test.id('A'), 'description', 'Car rental', 'amount', '13300', 'currency', 'JPY',
                     'exchange_rate_to_usd', '0.0067', 'is_pending', true),
  pe_test.splits(4434, 4433, 4433));
reset role;
select pe_test.check((select not is_pending and quoted_amount = 12000 from public.expenses where id = pe_test.eid('car')),
                     'editing a finalized expense keeps it final and the quote frozen');

-- Constraints.
select pe_test.check(pe_test.fails($q$update public.expenses set is_pending = true, quoted_amount = null where id = pe_test.eid('lunch')$q$)
                     is not null, 'pending needs a quote');

-- A payer who isn't the finalizer: the owner (A) finalizes B's pending USD dinner; A is notified too.
select pe_test.act('B');
select pe_test.add('dinner', 'Dinner', 90, 'USD', 1, true, pe_test.splits(30, 30, 30), 'B');
reset role;
select pe_test.act('A');
select pe_test.finalize('dinner', 105, 1, pe_test.splits(35, 35, 35));
reset role;
select pe_test.check((select count(*) filter (where user_id in (pe_test.id('B'), pe_test.id('C'))) = 2
                             and count(*) = 2
                      from public.notifications
                      where kind = 'expense_finalized' and (params ->> 'expense_id')::bigint = pe_test.eid('dinner')),
                     'B (payer) and C told when the owner finalizes');

select 'ALL PENDING EXPENSES TESTS PASSED';
rollback;
