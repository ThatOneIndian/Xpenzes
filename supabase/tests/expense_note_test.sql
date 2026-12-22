-- Tests for migrations/20261222120000_expense_note.sql (specs/expense-notes.md).
-- One transaction, ends in ROLLBACK.
--
--   supabase/tests/local/run.sh supabase/tests/expense_note_test.sql[:supabase/migrations/20261222120000_expense_note.sql]
--
-- Cast: A owns G; B is a member; X is in no group.

begin;

create schema en_test;
create table en_test.ids (k text primary key, v uuid);
insert into en_test.ids select k, gen_random_uuid() from unnest(array['A', 'B', 'X', 'G']) k;
create table en_test.saved (k text primary key, id bigint);
create function en_test.id(p text) returns uuid language sql stable as $$ select v from en_test.ids where k = p $$;
create function en_test.eid(p text) returns bigint language sql stable as $$ select id from en_test.saved where k = p $$;
create function en_test.act(p text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', en_test.id(p), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', en_test.id(p)::text, true);
  execute 'set local role authenticated';
end $$;
create function en_test.check(ok boolean, what text) returns void language plpgsql as $$
begin if ok is not true then raise exception 'EXPENSE NOTE TEST FAILED: %', what; end if; end $$;
create function en_test.fails(q text) returns text language plpgsql as $$
begin execute q; return null; exception when others then return sqlerrm; end $$;
create function en_test.splits(a numeric, b numeric) returns jsonb language sql stable as $$
  select jsonb_build_array(jsonb_build_object('user_id', en_test.id('A'), 'amount_owed', a::text),
                           jsonb_build_object('user_id', en_test.id('B'), 'amount_owed', b::text)) $$;
-- What Beta 6 sends: no note key.
create function en_test.old(p_desc text) returns jsonb language sql stable as $$
  select jsonb_build_object('group_id', en_test.id('G'), 'paid_by', en_test.id('A'), 'description', p_desc,
                            'amount', '60', 'currency', 'USD', 'exchange_rate_to_usd', '1', 'category', 'general') $$;
create function en_test.new(p_desc text, p_note text) returns jsonb language sql stable as $$
  select en_test.old(p_desc) || jsonb_build_object('note', p_note) $$;
create function en_test.last(p_key text) returns public.group_activity language sql stable as $$
  select * from public.group_activity where expense_id = en_test.eid(p_key) order by id desc limit 1 $$;
create function en_test.count(p_key text) returns bigint language sql stable as $$
  select count(*) from public.group_activity where expense_id = en_test.eid(p_key) $$;
create function en_test.add(p_key text, p_expense jsonb, p_frequency text default null) returns void language plpgsql as $$
begin
  insert into en_test.saved
    select p_key, (public.create_expense_with_splits(p_expense, en_test.splits(30, 30), p_frequency) ->> 'id')::bigint;
end $$;
create function en_test.edit(p_key text, p_expense jsonb) returns void language sql as $$
  select public.update_expense_with_splits(en_test.eid(p_key), p_expense, en_test.splits(30, 30)) $$;
grant usage on schema en_test to authenticated;
grant select, insert on all tables in schema en_test to authenticated;
grant execute on all functions in schema en_test to authenticated;

insert into auth.users (id, email)
  select v, lower(k) || '-en-' || substr(v::text, 1, 8) || '@example.invalid' from en_test.ids where k <> 'G';
insert into public.profiles (id, full_name) select v, 'En ' || k from en_test.ids where k <> 'G';
insert into public.groups (id, name, created_by) values (en_test.id('G'), 'Flat', en_test.id('A'));
insert into public.group_members (group_id, user_id, status)
  select en_test.id('G'), v, 'accepted' from en_test.ids where k in ('A', 'B');

-- >>> MIGRATION <<<

create function en_test.note(p_key text) returns text language sql stable as $$
  select note from public.expenses where id = en_test.eid(p_key) $$;
grant execute on function en_test.note(text) to authenticated;

-- ---------------------------------------------------------------- create
select en_test.act('A');
select en_test.add('plain', en_test.old('Old build'));
select en_test.check(en_test.note('plain') is null, 'no key: no note');
select en_test.add('blank', en_test.new('Blank', E' \n\t' || chr(8203) || chr(12288)));
select en_test.check(en_test.note('blank') is null, 'a blank note is null');
select en_test.add('dinner', en_test.new('Dinner', E'  Booking 1234\nAsk for "Ken" ' || chr(160)));
select en_test.check(en_test.note('dinner') = E'Booking 1234\nAsk for "Ken"', 'trimmed, inner line break kept');
select en_test.add('max', en_test.new('Max', repeat(chr(128184), 1000)));
select en_test.check(char_length(en_test.note('max')) = 1000, '1000 code points fit');
select en_test.check(en_test.fails(format('select public.create_expense_with_splits(%L::jsonb, %L::jsonb)',
    en_test.new('Long', repeat('x', 1001)), en_test.splits(30, 30))) = 'Notes can be at most 1000 characters.', '1001 refused');

-- ---------------------------------------------------------------- edit
select en_test.edit('dinner', en_test.old('Dinner'));
select en_test.check(en_test.note('dinner') like 'Booking%', 'an old build keeps the note');
select en_test.check(en_test.count('dinner') = 1, 'nothing changed: nothing logged');
select en_test.edit('dinner', en_test.new('Dinner', E'Booking 1234\nAsk for "Ken" '));
select en_test.check(en_test.count('dinner') = 1, 'same note after trimming: nothing logged');
select en_test.edit('dinner', en_test.new('Dinner', 'Booking 99'));
select en_test.check(en_test.note('dinner') = 'Booking 99', 'edited');
select en_test.check((en_test.last('dinner')).action = 'edited' and (en_test.last('dinner')).changes = array['note'],
                     'note change logged');
select en_test.check(to_jsonb(en_test.last('dinner'))::text not like '%Booking%', 'the log never holds the text');
select en_test.edit('dinner', en_test.new('Dinner', ''));
select en_test.check(en_test.note('dinner') is null, 'an empty note clears it');
select en_test.edit('dinner', en_test.new('Dinner', 'x'));
select en_test.edit('dinner', en_test.new('Dinner', null));
select en_test.check(en_test.note('dinner') is null, 'a null note clears it');
select en_test.check(en_test.fails(format('select public.update_expense_with_splits(%s, %L::jsonb, %L::jsonb)', en_test.eid('dinner'),
    en_test.new('Dinner', repeat('x', 1001)), en_test.splits(30, 30))) = 'Notes can be at most 1000 characters.', '1001 refused on edit');

-- ---------------------------------------------------------------- finalize keeps it
select en_test.add('car', en_test.new('Car', 'Full tank') || jsonb_build_object('is_pending', true));
select public.finalize_expense(en_test.eid('car'), jsonb_build_object('amount', '80', 'exchange_rate_to_usd', '1'), en_test.splits(40, 40));
select en_test.check(en_test.note('car') = 'Full tank', 'finalizing keeps the note');

-- ---------------------------------------------------------------- who
select en_test.act('B');
select en_test.check(en_test.note('car') = 'Full tank', 'a member reads the note');
select en_test.check(en_test.fails(format('select public.update_expense_with_splits(%s, %L::jsonb, %L::jsonb)', en_test.eid('car'),
    en_test.new('Car', 'mine'), en_test.splits(30, 30))) like 'Only the person who added it%', 'B can''t edit A''s note');
update public.expenses set note = 'direct' where id = en_test.eid('car');
select en_test.check(en_test.note('car') = 'Full tank', 'no direct writes');
select en_test.act('X');
select en_test.check((select count(*) from public.expenses where id = en_test.eid('car')) = 0, 'an outsider reads nothing');
select en_test.check(not has_function_privilege('authenticated', 'public._clean_expense_note(text)', 'execute'), 'helper is private');

-- ---------------------------------------------------------------- repeating
select en_test.act('A');
select en_test.add('rent', en_test.new('Rent', 'Includes water'), 'weekly');
select en_test.add('gym', en_test.old('Gym'), 'weekly');
reset role;
update public.recurring_expenses set next_run = current_date where group_id = en_test.id('G');
select public.process_recurring_expenses();
select en_test.check((select array_agg(note) from public.expenses where group_id = en_test.id('G') and description = 'Rent')
                     = array['Includes water', 'Includes water'], 'repeats carry the note');
select en_test.check((select count(*) from public.expenses where group_id = en_test.id('G') and description = 'Gym' and note is null) = 2,
                     'no note, none on repeats');

select 'expense note tests passed' as result;
rollback;
