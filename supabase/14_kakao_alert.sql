-- ════════════════════════════════════════════════════════════════
--  Bahayy Cafe — 14: 매일 저녁 요약을 카카오톡 "나에게 보내기"로 받기
--  (12_daily_alert.sql 다음에 실행. 여러 번 실행해도 안전합니다.)
--
--  · 텔레그램과 카카오톡 중 하나를 고릅니다 (앱 관리 탭 → 📲 매일 요약 알림).
--  · 카카오 토큰은 비공개 스키마(cafe_private)에만 저장되고, 서버가 알아서 갱신합니다.
--  · 카카오 API 는 form 형식이라 pg_net(JSON 전용) 대신 http 확장(동기 호출)을 씁니다.
--  · 카카오 텍스트 메시지는 한 통에 200자까지라 요약이 길면 여러 통으로 나눠 보냅니다.
-- ════════════════════════════════════════════════════════════════

create extension if not exists http with schema extensions;

alter table cafe_private.alert_config
  add column if not exists channel text not null default 'telegram',   -- telegram / kakao
  add column if not exists kakao_rest_key text,
  add column if not exists kakao_secret text,
  add column if not exists kakao_redirect text,                        -- 앱 주소 (Redirect URI · 메시지 링크)
  add column if not exists kakao_access text,
  add column if not exists kakao_refresh text,
  add column if not exists kakao_access_exp timestamptz,
  add column if not exists kakao_refresh_exp timestamptz,
  add column if not exists last_status integer,
  add column if not exists last_error text;

-- 카카오 API 호출 (form 형식, 동기)
create or replace function cafe_private.kakao_post(p_url text, p_form jsonb, p_bearer text default null)
returns extensions.http_response language plpgsql security definer set search_path = cafe_private, extensions, public as $$
declare r extensions.http_response;
begin
  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT', '15');
  select * into r from extensions.http(row('POST', p_url,
      case when p_bearer is null then array[]::extensions.http_header[]
           else array[row('Authorization', 'Bearer ' || p_bearer)::extensions.http_header] end,
      'application/x-www-form-urlencoded;charset=utf-8',
      extensions.urlencode(p_form))::extensions.http_request);
  return r;
end $$;

-- 유효한 access token (만료 5분 전이면 refresh token 으로 갱신)
create or replace function cafe_private.kakao_token(p_force boolean default false) returns text
language plpgsql security definer set search_path = cafe_private, extensions, public as $$
declare c cafe_private.alert_config; r extensions.http_response; j jsonb; f jsonb;
begin
  select * into c from cafe_private.alert_config where id = 1;
  if c.kakao_refresh is null then raise exception '카카오 연결 안 됨'; end if;
  if not p_force and c.kakao_access is not null and c.kakao_access_exp > now() + interval '5 minutes' then return c.kakao_access; end if;
  f := jsonb_build_object('grant_type', 'refresh_token', 'client_id', c.kakao_rest_key, 'refresh_token', c.kakao_refresh);
  if coalesce(c.kakao_secret, '') <> '' then f := f || jsonb_build_object('client_secret', c.kakao_secret); end if;
  r := cafe_private.kakao_post('https://kauth.kakao.com/oauth/token', f);
  begin j := r.content::jsonb; exception when others then j := '{}'::jsonb; end;
  if r.status <> 200 or j->>'access_token' is null then
    update cafe_private.alert_config set last_status = r.status, last_error = left('토큰 갱신 실패: ' || coalesce(r.content, ''), 300) where id = 1;
    raise exception '카카오 토큰 갱신 실패 (%): %', r.status, left(coalesce(r.content, ''), 200);
  end if;
  update cafe_private.alert_config set
    kakao_access = j->>'access_token',
    kakao_access_exp = now() + make_interval(secs => coalesce((j->>'expires_in')::int, 21599)),
    kakao_refresh = coalesce(j->>'refresh_token', kakao_refresh),
    kakao_refresh_exp = case when j ? 'refresh_token' then now() + make_interval(secs => coalesce((j->>'refresh_token_expires_in')::int, 5183999)) else kakao_refresh_exp end
  where id = 1;
  return j->>'access_token';
end $$;

-- 글을 200자 이하로 나눠 "나에게 보내기"
create or replace function cafe_private.kakao_send(p_text text) returns text
language plpgsql security definer set search_path = cafe_private, extensions, public as $$
declare c cafe_private.alert_config; tok text; chunks text[] := '{}'; buf text := ''; ln text; piece text;
        i integer; n integer; body text; r extensions.http_response; lim constant integer := 192;
begin
  select * into c from cafe_private.alert_config where id = 1;
  foreach ln in array string_to_array(coalesce(p_text, ''), E'\n') loop
    while char_length(ln) > lim loop                       -- 한 줄이 너무 길면 자르기
      if buf <> '' then chunks := chunks || buf; buf := ''; end if;
      chunks := chunks || left(ln, lim); ln := substr(ln, lim + 1);
    end loop;
    if buf = '' then buf := ln;
    elsif char_length(buf) + 1 + char_length(ln) <= lim then buf := buf || E'\n' || ln;
    else chunks := chunks || buf; buf := ln; end if;
  end loop;
  if buf <> '' then chunks := chunks || buf; end if;
  n := cardinality(chunks);
  if n = 0 then return 'empty'; end if;
  tok := cafe_private.kakao_token(false);
  for i in 1..n loop
    piece := case when n > 1 then format('(%s/%s) ', i, n) else '' end || chunks[i];
    body := jsonb_build_object('object_type', 'text', 'text', piece, 'button_title', '앱 열기',
              'link', jsonb_build_object('web_url', coalesce(c.kakao_redirect, ''), 'mobile_web_url', coalesce(c.kakao_redirect, '')))::text;
    r := cafe_private.kakao_post('https://kapi.kakao.com/v2/api/talk/memo/default/send', jsonb_build_object('template_object', body), tok);
    if r.status = 401 then                                  -- 토큰이 막 만료된 경우 한 번 다시
      tok := cafe_private.kakao_token(true);
      r := cafe_private.kakao_post('https://kapi.kakao.com/v2/api/talk/memo/default/send', jsonb_build_object('template_object', body), tok);
    end if;
    if r.status <> 200 then
      update cafe_private.alert_config set last_status = r.status, last_error = left(coalesce(r.content, ''), 300) where id = 1;
      return 'error';
    end if;
  end loop;
  update cafe_private.alert_config set last_status = 200, last_error = null where id = 1;
  return 'sent';
end $$;

-- 앱에서: 카카오 로그인 후 받은 인가 코드로 연결 (+ 테스트 전송은 앱이 따로 호출)
create or replace function cafe.kakao_connect(p_rest_key text, p_secret text, p_redirect text, p_code text) returns jsonb
language plpgsql security definer set search_path = cafe, cafe_private, extensions, public as $$
declare r extensions.http_response; j jsonb; f jsonb;
begin
  if coalesce(trim(p_rest_key), '') = '' or coalesce(trim(p_code), '') = '' or coalesce(p_redirect, '') !~ '^https?://' then
    raise exception 'REST API 키·인가 코드·앱 주소가 필요합니다';
  end if;
  f := jsonb_build_object('grant_type', 'authorization_code', 'client_id', trim(p_rest_key), 'redirect_uri', p_redirect, 'code', trim(p_code));
  if coalesce(trim(p_secret), '') <> '' then f := f || jsonb_build_object('client_secret', trim(p_secret)); end if;
  r := cafe_private.kakao_post('https://kauth.kakao.com/oauth/token', f);
  begin j := r.content::jsonb; exception when others then j := '{}'::jsonb; end;
  if r.status <> 200 or j->>'refresh_token' is null then
    return jsonb_build_object('ok', false, 'status', r.status, 'error', coalesce(j->>'error_description', j->>'msg', left(coalesce(r.content, ''), 200)));
  end if;
  if position('talk_message' in coalesce(j->>'scope', 'talk_message')) = 0 then
    return jsonb_build_object('ok', false, 'status', 403, 'error', '카카오톡 메시지 전송 동의(talk_message)가 빠졌습니다');
  end if;
  update cafe_private.alert_config set
    channel = 'kakao', enabled = true,
    kakao_rest_key = trim(p_rest_key), kakao_secret = nullif(trim(p_secret), ''), kakao_redirect = p_redirect,
    kakao_access = j->>'access_token',
    kakao_access_exp = now() + make_interval(secs => coalesce((j->>'expires_in')::int, 21599)),
    kakao_refresh = j->>'refresh_token',
    kakao_refresh_exp = now() + make_interval(secs => coalesce((j->>'refresh_token_expires_in')::int, 5183999)),
    last_status = null, last_error = null
  where id = 1;
  return jsonb_build_object('ok', true);
end $$;
grant execute on function cafe.kakao_connect(text, text, text, text) to anon, authenticated;

-- 앱에서: 텔레그램 / 카카오톡 고르기 (연결된 쪽만 고를 수 있음)
create or replace function cafe.set_alert_channel(p_channel text) returns void
language plpgsql security definer set search_path = cafe, public as $$
begin
  if p_channel not in ('telegram', 'kakao') then raise exception 'telegram 또는 kakao'; end if;
  update cafe_private.alert_config set channel = p_channel where id = 1;
end $$;
grant execute on function cafe.set_alert_channel(text) to anon, authenticated;

-- 보내기: 고른 채널로 (예약 실행 + 앱의 '지금 보내기')
create or replace function cafe.send_daily_summary(p_date date default null) returns text
language plpgsql security definer set search_path = cafe, public as $$
declare cfg cafe_private.alert_config; rid bigint; res text;
begin
  select * into cfg from cafe_private.alert_config where id = 1;
  if not cfg.enabled and p_date is null then return 'disabled'; end if;
  if cfg.channel = 'kakao' then
    if cfg.kakao_refresh is null then return 'not_configured'; end if;
    begin
      res := cafe_private.kakao_send(cafe.daily_summary_text(p_date));
    exception when others then
      update cafe_private.alert_config set last_error = left(sqlerrm, 300), last_status = coalesce(last_status, 0) where id = 1;
      res := 'error';
    end;
    update cafe_private.alert_config set last_sent_at = now(), last_request_id = null where id = 1;
    return res;
  end if;
  if cfg.bot_token is null or cfg.chat_id is null then return 'not_configured'; end if;
  select net.http_post(
    url := 'https://api.telegram.org/bot' || cfg.bot_token || '/sendMessage',
    body := jsonb_build_object('chat_id', cfg.chat_id, 'text', cafe.daily_summary_text(p_date), 'disable_web_page_preview', true),
    headers := '{"Content-Type":"application/json"}'::jsonb) into rid;
  update cafe_private.alert_config set last_sent_at = now(), last_request_id = rid, last_status = null, last_error = null where id = 1;
  return 'sent';
end $$;
grant execute on function cafe.send_daily_summary(date) to anon, authenticated;

create or replace function cafe.alert_status() returns jsonb
language sql stable security definer set search_path = cafe, public as $$
  select jsonb_build_object(
    'channel', c.channel,
    'configured', case when c.channel = 'kakao' then c.kakao_refresh is not null else c.bot_token is not null and c.chat_id is not null end,
    'telegram_ready', c.bot_token is not null and c.chat_id is not null,
    'kakao_ready', c.kakao_refresh is not null,
    'kakao_refresh_exp', c.kakao_refresh_exp,
    'enabled', c.enabled, 'hour', c.send_hour,
    'chat_hint', case when c.chat_id is null then null else '…' || right(c.chat_id, 3) end,
    'last_sent_at', c.last_sent_at,
    'last_status', coalesce(c.last_status, (select status_code from net._http_response r where r.id = c.last_request_id)),
    'last_error', coalesce(c.last_error, (select coalesce(error_msg, case when status_code >= 400 then left(content, 200) end) from net._http_response r where r.id = c.last_request_id)))
  from cafe_private.alert_config c where c.id = 1
$$;
grant execute on function cafe.alert_status() to anon, authenticated;

-- 알림을 꺼 둬도 카카오 연결이 끊기지 않게 주 1회 토큰 갱신 (refresh token 은 남은 기간이 1달 미만일 때 새로 발급됨)
create or replace function cafe_private.kakao_keepalive() returns void
language plpgsql security definer set search_path = cafe_private, public as $$
begin
  if exists (select 1 from cafe_private.alert_config where id = 1 and kakao_refresh is not null) then
    perform cafe_private.kakao_token(true);
  end if;
exception when others then null;  -- 실패 내용은 last_error 에 남음
end $$;
select cron.schedule('bahayy-kakao-keepalive', '20 3 * * 1', 'select cafe_private.kakao_keepalive()');
