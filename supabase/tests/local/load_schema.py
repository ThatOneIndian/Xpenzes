#!/usr/bin/env python3
"""Prints a runnable script built from supabase/schema.sql (a reference snapshot assembled from
catalog queries, so its statements are not in dependency order and its triggers are comments).
Every statement is stored in a temp table and executed in a loop, each in its own subtransaction,
until a pass makes no progress; whatever still fails is printed and the script errors out.
The commented-out triggers of the snapshot's Triggers section are added as statements.
With --data (supabase/local/backend.sh) the rows migrations insert into storage.buckets,
notification_strings and blocked_terms are replayed too; the snapshot holds no data."""
import re, sys

def split(sql):
    out, buf, i, n = [], [], 0, len(sql)
    while i < n:
        c = sql[i]
        if sql.startswith('--', i):
            j = sql.find('\n', i); j = n if j < 0 else j
            i = j; continue
        if sql.startswith('/*', i):
            j = sql.find('*/', i) + 2; i = j; continue
        if c == "'":
            j = i + 1
            while True:
                j = sql.find("'", j)
                if sql.startswith("''", j): j += 2; continue
                break
            buf.append(sql[i:j + 1]); i = j + 1; continue
        if c == '$':
            m = re.match(r'\$[A-Za-z_]*\$', sql[i:])
            if m:
                tag = m.group(0); j = sql.find(tag, i + len(tag)) + len(tag)
                buf.append(sql[i:j]); i = j; continue
        if c == ';':
            s = ''.join(buf).strip()
            if s: out.append(s)
            buf = []; i += 1; continue
        buf.append(c); i += 1
    s = ''.join(buf).strip()
    if s: out.append(s)
    return out

data = '--data' in sys.argv
files = [a for a in sys.argv[1:] if a != '--data']
src = open(files[0], encoding='utf-8').read()
stmts = split(src)
# A trigger comment may continue over several "--" lines (e.g. a long WHEN clause).
stmts += [a + ' ' + re.sub(r'\n--\s+', ' ', b) for a, b in re.findall(
    r'^-- (create trigger [^\n]*)\n--\s+(for each row (?:[^;\n]|\n--)*);', src, re.M)]
m = re.search(r'^-- Publication supabase_realtime: (.*)$', src, re.M)
if m:
    stmts += ['alter publication supabase_realtime add table ' + ', '.join('public.' + t.strip() for t in m.group(1).split(','))]
for s in stmts:
    if '$load$' in s: sys.exit('statement contains $load$')
print('set check_function_bodies = off;')
print('create temp table _load (n int primary key, sql text, done boolean default false, err text);')
for k, s in enumerate(stmts):
    print(f'insert into _load (n, sql) values ({k}, $load${s}$load$);')
print(r'''do $do$
declare r record; progress boolean := true; left_ int;
begin
  while progress loop
    progress := false;
    for r in select n, sql from _load where not done order by n loop
      begin
        execute r.sql;
        update _load set done = true, err = null where n = r.n;
        progress := true;
      exception when others then
        update _load set err = sqlerrm where n = r.n;
      end;
    end loop;
  end loop;
  select count(*) into left_ from _load where not done;
  if left_ > 0 then
    for r in select n, err, left(sql, 160) s from _load where not done order by n loop
      raise warning 'schema.sql statement % failed: % | %', r.n, r.err, r.s;
    end loop;
    raise exception '% schema.sql statements could not be loaded', left_;
  end if;
end
$do$;''')

# The snapshot doesn't record every privilege change; replay grant/revoke statements of the
# migrations given after the snapshot path (in order). Ones naming objects that no longer exist
# are skipped.
grants = []
for f in files[1:]:
    for st in split(open(f, encoding='utf-8').read()):
        if re.match(r'(grant|revoke)\s', st, re.I):
            grants.append(st)
print('create temp table _grants (n int primary key, sql text);')
for k, st in enumerate(grants):
    print(f'insert into _grants values ({k}, $load${st}$load$);')
print(r'''do $do$
declare r record;
begin
  for r in select sql from _grants order by n loop
    begin execute r.sql; exception when others then null; end;
  end loop;
end
$do$;''')

if data:
    for f in files[1:]:
        for st in split(open(f, encoding='utf-8').read()):
            if re.match(r'(insert into|update|delete from)\s+(storage\.buckets|public\.notification_strings|public\.blocked_terms)\b', st, re.I):
                print(st + ';')
