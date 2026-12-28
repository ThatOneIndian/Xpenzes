# Handling reports (specs/chat-safety.md)

Everything here runs in the Supabase dashboard's SQL editor. The apps can't read or change any of it.
Both stores expect reports to be looked at quickly; Apple's guideline is within 24 hours.

## Who gets told about new reports

```sql
insert into public.moderators (user_id) select id from public.profiles where username = '<username>';
```

That account gets a notification and a push ("New report #12: message (harassment)") for every new report.
Several people can be moderators. Without any, reports are only in the table.

## See the open reports

```sql
select r.id, r.created_at, r.kind, r.reason, r.details, r.snapshot, p.username as reported, r.reported_user_id,
       (select count(*) from public.content_reports o where o.reported_user_id = r.reported_user_id) as reports_about_them
from public.content_reports r left join public.profiles p on p.id = r.reported_user_id
where r.status = 'open' order by r.created_at;
```

`snapshot` holds the text as it was when it was reported, also when the original has been changed or deleted since.
A photo is `snapshot->>'photo_path'` (bucket `chat-photos`) and a receipt `snapshot->>'receipt_path'` (bucket
`receipts`): open the path under Storage in the dashboard. A photo deleted by its author is gone from Storage.

## Close a report

```sql
select public.resolve_report(12, 'dismiss');  -- nothing wrong with it
select public.resolve_report(12, 'remove');   -- take the content away
select public.resolve_report(12, 'suspend');  -- the same, and the person can't sign in any more
```

- `remove`: a message or comment is deleted. An expense keeps its amount, so nobody's balance changes, but its description
  becomes "Removed" and it loses its note and receipt. A reported person loses their name and username.
- `suspend` also removes the name of the person behind the content. A phone that is signed in can keep working for up to an
  hour, until its access token runs out.
- Every open report about the same thing closes with it. Nobody is told who reported them.
- A removed receipt's file stays in Storage. Delete it by hand at the path from `snapshot`.

End a suspension (the name has to be typed in again by the person):

```sql
update auth.users set banned_until = null where id = '<reported_user_id>';
```

Closed reports are deleted after a year by the daily cron job `purge-content-reports`.

## The word filter

`blocked_terms` holds the patterns. They are matched against lower-case text with full-width letters, invisible characters and
repeated spaces evened out. Look at the existing rows and the comments in `migrations/20261228130000_chat_safety.sql`
before adding one, and try it on normal text first:

```sql
select public._has_blocked_term('some text');
```
