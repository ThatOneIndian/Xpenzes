-- Native push (specs/notifications.md "Native push" P7-P12, group-chat.md rule 15).
-- push_tokens learns the platform (ios / android / expo) and, for iOS, the APNs environment.
-- Notification pushes go to Expo (old installs) and to the send-push edge function (native).
-- Chat pushes are flushed from group_chat_push_queue every minute by pg_cron.
-- The edge function URL is public; it only accepts requests carrying the shared secret, which the
-- database reads from vault (name push_webhook_secret). Without that secret nothing native is sent.
-- File is pure ASCII.

-- >>> MIGRATION <<<

-- 1. Tokens ------------------------------------------------------------------------------------
alter table public.push_tokens
  add column if not exists platform text not null default 'expo',
  add column if not exists apns_env text;

alter table public.push_tokens
  add constraint push_tokens_platform_valid check (platform in ('ios', 'android', 'expo')),
  add constraint push_tokens_apns_env_valid check (
    (platform = 'ios' and apns_env is not null and apns_env in ('sandbox', 'production'))
    or (platform <> 'ios' and apns_env is null)),
  add constraint push_tokens_token_shape check (
    case platform
      when 'ios' then token ~ '^[0-9a-f]{64,200}$'
      when 'android' then token ~ '^[A-Za-z0-9:_-]+$' and length(token) between 20 and 4096
      else token ~ '^Expo(nent)?PushToken\[[^]]{1,200}\]$'
    end);

drop function if exists public.register_push_token(text);

create or replace function public.register_push_token(
  p_token text, p_platform text default 'expo', p_apns_env text default null)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_me uuid := auth.uid();
  v_platform text := coalesce(p_platform, 'expo');
  v_token text := btrim(coalesce(p_token, ''));
begin
  if v_me is null then
    raise exception 'You need to be signed in';
  end if;
  if v_platform = 'ios' then
    v_token := lower(v_token);
  end if;
  insert into public.push_tokens (token, user_id, platform, apns_env, updated_at)
  values (v_token, v_me, v_platform, case when v_platform = 'ios' then p_apns_env end, now())
  on conflict (token) do update
    set user_id = excluded.user_id,
        platform = excluded.platform,
        apns_env = excluded.apns_env,
        updated_at = now();
exception
  when check_violation then
    raise exception 'Invalid push token' using errcode = '22023';
end;
$function$;

revoke all on function public.register_push_token(text, text, text) from public, anon;
grant execute on function public.register_push_token(text, text, text) to authenticated;

create or replace function public.unregister_push_token(p_token text)
returns void
language sql
security definer
set search_path to ''
as $function$
  delete from public.push_tokens
  where user_id = auth.uid()
    and token in (btrim(coalesce(p_token, '')), lower(btrim(coalesce(p_token, ''))));
$function$;

revoke all on function public.unregister_push_token(text) from public, anon;
grant execute on function public.unregister_push_token(text) to authenticated;

-- 2. Senders (server-only) ----------------------------------------------------------------------
-- Native: one POST to the edge function. Returns the pg_net request id, or null when nothing was
-- sent (no messages, or the shared secret is not configured).
create or replace function public._push_send_native(p_messages jsonb)
returns bigint
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_secret text;
begin
  if p_messages is null or jsonb_typeof(p_messages) <> 'array' or jsonb_array_length(p_messages) = 0 then
    return null;
  end if;
  select s.decrypted_secret into v_secret
  from vault.decrypted_secrets s where s.name = 'push_webhook_secret'
  limit 1;
  if v_secret is null or v_secret = '' then
    return null;
  end if;
  return net.http_post(
    url := 'https://xsdkwyudysilhzvlhfvd.supabase.co/functions/v1/send-push',
    body := jsonb_build_object('messages', p_messages),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    timeout_milliseconds := 10000
  );
end;
$function$;

revoke all on function public._push_send_native(jsonb) from public, anon, authenticated;

create or replace function public._push_send_expo(p_messages jsonb)
returns bigint
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if p_messages is null or jsonb_typeof(p_messages) <> 'array' or jsonb_array_length(p_messages) = 0 then
    return null;
  end if;
  return net.http_post(
    url := 'https://exp.host/--/api/v2/push/send',
    body := p_messages,
    headers := '{"Content-Type": "application/json", "Accept": "application/json"}'::jsonb
  );
end;
$function$;

revoke all on function public._push_send_expo(jsonb) from public, anon, authenticated;

-- Builds and sends one push to every token of p_user. p_data values must be strings.
create or replace function public._push_to_user(
  p_user uuid, p_title text, p_body text, p_data jsonb, p_thread text)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_expo jsonb;
  v_native jsonb;
begin
  if p_user is null or p_body is null then
    return;
  end if;

  select jsonb_agg(jsonb_build_object(
           'to', t.token, 'title', coalesce(p_title, 'Xpenzes'), 'body', p_body,
           'sound', 'default', 'data', coalesce(p_data, '{}'::jsonb)))
  into v_expo
  from public.push_tokens t
  where t.user_id = p_user and t.platform = 'expo';

  select jsonb_agg(jsonb_build_object(
           'token', t.token, 'platform', t.platform, 'apns_env', t.apns_env,
           'title', coalesce(p_title, 'Xpenzes'), 'body', p_body,
           'data', coalesce(p_data, '{}'::jsonb), 'thread_id', coalesce(p_thread, 'xpenzes')))
  into v_native
  from public.push_tokens t
  where t.user_id = p_user and t.platform in ('ios', 'android');

  perform public._push_send_expo(v_expo);
  perform public._push_send_native(v_native);
end;
$function$;

revoke all on function public._push_to_user(uuid, text, text, jsonb, text) from public, anon, authenticated;

-- 3. Notification push (trigger notifications_send_push keeps calling this) ----------------------
create or replace function public.send_push_for_notification()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_title text;
  v_body text;
  v_locale text;
begin
  select p.locale into v_locale from public.profiles p where p.id = new.user_id;
  select r.title, r.body into v_title, v_body
  from public.render_notification(new.kind, new.params, coalesce(v_locale, 'en')) r;
  if v_body is null then
    select coalesce(full_name, 'Xpenzes') into v_title from public.profiles where id = new.sender_id;
    v_body := new.message;
  end if;

  perform public._push_to_user(
    new.user_id, v_title, v_body,
    jsonb_build_object(
      'type', coalesce(new.type, ''),
      'kind', coalesce(new.kind, ''),
      'notification_id', new.id::text,
      'group_id', coalesce(new.group_id::text, '')),
    coalesce(new.group_id::text, 'xpenzes'));

  return new;
exception when others then
  -- Never block the notification insert because of a push problem
  return new;
end;
$function$;

-- 4. Chat push flush ----------------------------------------------------------------------------
-- Title/body of a queued chat push in p_locale (notifications.md P9). Null body = nothing to send.
create or replace function public._render_chat_push(p_payload jsonb, p_count int, p_locale text,
  out title text, out body text)
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_loc text := case when p_locale in ('ja', 'zh-Hans', 'zh-Hant') then p_locale else 'en' end;
  v_ws text := (select string_agg(chr(c), '' order by c)
                from unnest(array[9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196,
                                  8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288]) c);
  v_name text;
  v_who text;
  v_group text;
  v_preview text;
  v_direct boolean;
begin
  title := null;
  body := null;
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    return;
  end if;
  if jsonb_typeof(p_payload -> 'preview') = 'string' then v_preview := p_payload ->> 'preview'; end if;
  if v_preview is null or v_preview = '' then
    return;
  end if;
  if jsonb_typeof(p_payload -> 'sender') = 'string' then v_name := p_payload ->> 'sender'; end if;
  if v_name = 'Deleted user' then
    v_who := public._l10n('Deleted user', v_loc);
  else
    v_who := substring(v_name from '[^' || v_ws || ']+');
    if v_who is null then
      v_who := public._l10n('Someone', v_loc);
    end if;
  end if;
  if jsonb_typeof(p_payload -> 'group_name') = 'string' then v_group := p_payload ->> 'group_name'; end if;
  v_direct := coalesce(p_payload -> 'is_direct' = 'true'::jsonb, false);

  if v_direct then
    title := v_who;
    body := v_preview;
  else
    title := coalesce(nullif(v_group, ''), 'Xpenzes')
             || case when coalesce(p_count, 1) > 1 then ' (' || p_count || ')' else '' end;
    body := v_who || ': ' || v_preview;
  end if;
end;
$function$;

revoke all on function public._render_chat_push(jsonb, int, text) from public, anon, authenticated;

-- Sends and deletes queued chat pushes. Rows updated in the last 10 seconds wait (a burst
-- collapses); rows older than 1 hour are dropped unsent (stale). Returns the number sent.
create or replace function public.flush_group_chat_pushes()
returns int
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  r record;
  v_locale text;
  v_title text;
  v_body text;
  v_sent int := 0;
begin
  for r in
    delete from public.group_chat_push_queue q
    where q.updated_at <= now() - interval '10 seconds'
    returning q.*
  loop
    begin
      continue when r.updated_at < now() - interval '1 hour';
      continue when not public._is_group_member(r.group_id, r.recipient_id);
      continue when exists (select 1 from public.group_chat_reads c
                            where c.group_id = r.group_id and c.user_id = r.recipient_id
                              and (c.muted or c.chat_open_until > now()));
      continue when not exists (select 1 from auth.users u
                                where u.id = r.recipient_id and u.deleted_at is null);

      select p.locale into v_locale from public.profiles p where p.id = r.recipient_id;
      select x.title, x.body into v_title, v_body
      from public._render_chat_push(r.payload, r.message_count, coalesce(v_locale, 'en')) x;
      continue when v_body is null;

      perform public._push_to_user(
        r.recipient_id, v_title, v_body,
        jsonb_build_object('type', 'chat_message', 'kind', 'chat_message', 'notification_id', '',
                           'group_id', r.group_id::text),
        'chat-' || r.group_id::text);
      v_sent := v_sent + 1;
    exception when others then
      null;  -- one bad row never stops the rest
    end;
  end loop;
  return v_sent;
end;
$function$;

revoke all on function public.flush_group_chat_pushes() from public, anon, authenticated;

-- 5. Schedule -----------------------------------------------------------------------------------
do $do$
begin
  if exists (select 1 from cron.job where jobname = 'flush-group-chat-pushes') then
    perform cron.unschedule('flush-group-chat-pushes');
  end if;
  perform cron.schedule('flush-group-chat-pushes', '* * * * *', 'select public.flush_group_chat_pushes()');
end;
$do$;
