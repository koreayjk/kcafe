-- ════════════════════════════════════════════════════════════════
--  Bahayy Cafe — 12: 매일 저녁 요약 알림 (텔레그램) + 고정비 자동 등록 예약
--  (11_owner_tools.sql 다음에 실행. 여러 번 실행해도 안전합니다.)
--
--  · Supabase 의 pg_cron(예약 실행)·pg_net(외부 전송)을 사용합니다 — 이 프로젝트에 이미 켜져 있음.
--  · 봇 토큰은 앱에서 읽을 수 없는 비공개 스키마(cafe_private)에만 저장됩니다.
--  · 앱의 관리 탭 → '📲 매일 요약 알림'에서 연결·시각 설정·미리보기·테스트 전송.
--  · 이 파일은 직원 모드 테스트 공간(cafe_test)에는 복사하지 않습니다.
-- ════════════════════════════════════════════════════════════════

create schema if not exists cafe_private;
revoke all on schema cafe_private from anon, authenticated;

create table if not exists cafe_private.alert_config(
  id integer primary key default 1 check (id = 1),
  bot_token text, chat_id text,
  enabled boolean not null default true,
  send_hour integer not null default 23 check (send_hour between 0 and 23),  -- 필리핀 시각
  last_sent_at timestamptz, last_request_id bigint
);
insert into cafe_private.alert_config(id) values (1) on conflict do nothing;

create or replace function cafe_private.peso(x numeric) returns text language sql immutable as $$
  select (case when x < 0 then '−' else '' end) || '₱' ||
         to_char(abs(round(coalesce(x, 0), 2)), case when round(coalesce(x, 0), 2) = trunc(coalesce(x, 0)) then 'FM999,999,990' else 'FM999,999,990.00' end)
$$;

-- 하루 요약 글 (앱 미리보기와 텔레그램 전송이 같은 글을 씀)
create or replace function cafe.daily_summary_text(p_date date default null) returns text
language plpgsql stable security definer set search_path = cafe, public as $$
declare
  d date := coalesce(p_date, (now() at time zone 'Asia/Manila')::date);
  c cafe.closings; diff numeric; mdiff numeric; streak integer := 0; r record;
  lines text[] := '{}'; att text[] := '{}'; tmp text; n integer; exp numeric;
  wd text := (array['일','월','화','수','목','금','토'])[extract(dow from d)::int + 1];
begin
  lines := lines || format('☕ Bahayy Cafe · %s (%s)', to_char(d, 'MM/DD'), wd);

  -- 매출·현금 차액
  select * into c from cafe.closings where date = d;
  if c.id is null then
    lines := lines || '⚠️ 마감 미입력'::text;
  else
    diff := cafe.closing_diff(c);
    lines := lines || format('💰 매출 %s (현금 %s · GCash %s · 카드 %s)', cafe_private.peso(c.cash + c.gcash + coalesce(c.card, 0)),
      cafe_private.peso(c.cash), cafe_private.peso(c.gcash), cafe_private.peso(coalesce(c.card, 0)));
    select coalesce(sum(cafe.closing_diff(x)), 0) into mdiff from cafe.closings x where x.date >= date_trunc('month', d)::date and x.date <= d;
    for r in select cafe.closing_diff(x) as v from cafe.closings x where x.date <= d order by x.date desc limit 31 loop
      exit when r.v >= 0; streak := streak + 1;
    end loop;
    lines := lines || format('💵 현금 차액 %s%s · 이번 달 누적 %s', case when diff = 0 then '0 ✓' else cafe_private.peso(diff) end,
      case when diff <> 0 and coalesce(c.diff_reason, '') <> '' then ' (사유: ' || c.diff_reason || ')' else '' end, cafe_private.peso(mdiff));
    if streak >= 3 then lines := lines || format('🚨 %s일 연속 현금 부족', streak); end if;
  end if;
  select coalesce(sum(amount), 0) into exp from cafe.expenses where date = d;
  if exp > 0 then lines := lines || ('💸 지출 ' || cafe_private.peso(exp)); end if;

  -- 근무
  for r in
    select e.name, a.id, a.clock_in, a.clock_out, a.verified, a.manual_edit, e.shift_start,
           (select count(distinct area) from cafe.clean_photos p where p.attendance_id = a.id) as clean,
           row_number() over (partition by a.employee_id order by a.clock_in) as k
      from cafe.attendance a join cafe.employees e on e.id = a.employee_id
     where a.date = d order by a.clock_in
  loop
    tmp := format('%s %s–%s %s', r.name, to_char(r.clock_in at time zone 'Asia/Manila', 'HH24:MI'),
      coalesce(to_char(r.clock_out at time zone 'Asia/Manila', 'HH24:MI'), '?'), case when r.verified then '✅' else '⚠️' end);
    if r.k = 1 and (r.clock_in at time zone 'Asia/Manila')::time > r.shift_start then
      tmp := tmp || format(' 지각 %s분', round(extract(epoch from ((r.clock_in at time zone 'Asia/Manila')::time - r.shift_start)) / 60));
    end if;
    if r.clock_out is null then tmp := tmp || ' (근무 중/퇴근 누락)';
    elsif r.clean < 4 then tmp := tmp || format(' 🧹%s/4', r.clean); end if;
    if r.manual_edit then tmp := tmp || ' (수정됨)'; end if;
    att := att || tmp;
  end loop;
  lines := lines || case when cardinality(att) = 0 then '👥 출근 기록 없음' else '👥 ' || array_to_string(att, E'\n    ') end;
  select count(*) into n from cafe.attendance where clock_out is null and clock_in < now() - interval '16 hours';
  if n > 0 then lines := lines || format('⏰ 퇴근 누락 %s건 — 근태 탭에서 입력 필요', n); end if;

  -- 재고 확인 · 저재고
  select string_agg(format('%s %s%s', i.name, case when s.diff > 0 then '+' else '' end, trim(to_char(s.diff, 'FM999990.##'))), ', '), count(*)
    into tmp, n
    from (select distinct on (item_id) * from cafe.stock_checks where date = d order by item_id, id desc) s
    join cafe.inventory_items i on i.id = s.item_id where s.diff <> 0;
  if n > 0 then lines := lines || format('📋 재고 불일치 %s: %s', n, tmp);
  elsif exists (select 1 from cafe.stock_checks where date = d) then lines := lines || '📋 재고 확인 모두 일치 ✓'::text;
  elsif exists (select 1 from cafe.inventory_items where daily_check and active) then lines := lines || '📋 재고 확인 안 함'::text;
  end if;
  select count(*), string_agg(name, ', ') into n, tmp from (select name from cafe.inventory_items where active and stock < reorder_level order by name limit 6) x;
  if n > 0 then lines := lines || format('🔴 저재고: %s', tmp); end if;

  -- 승인 대기 · 메모
  select count(*) into n from kfr.supply_requests where source = 'CAFE' and status = 'PENDING';
  if n > 0 then lines := lines || format('📦 승인 대기 주문요청 %s건', n); end if;
  select count(*) into n from kfr.supply_requests where source = 'CAFE' and status = 'DELIVERED' and received_at is null;
  if n > 0 then lines := lines || format('🚚 배송완료·입고 대기 %s건', n); end if;
  select count(*) into n from cafe.notes where not resolved;
  if n > 0 then lines := lines || format('📝 미해결 메모 %s건', n); end if;
  return array_to_string(lines, E'\n');
end $$;
grant execute on function cafe.daily_summary_text(date) to anon, authenticated;

-- 텔레그램으로 보내기 (예약 실행 + 앱의 '테스트 보내기')
create or replace function cafe.send_daily_summary(p_date date default null) returns text
language plpgsql security definer set search_path = cafe, public as $$
declare cfg cafe_private.alert_config; rid bigint;
begin
  select * into cfg from cafe_private.alert_config where id = 1;
  if cfg.bot_token is null or cfg.chat_id is null then return 'not_configured'; end if;
  if not cfg.enabled and p_date is null then return 'disabled'; end if;
  select net.http_post(
    url := 'https://api.telegram.org/bot' || cfg.bot_token || '/sendMessage',
    body := jsonb_build_object('chat_id', cfg.chat_id, 'text', cafe.daily_summary_text(p_date), 'disable_web_page_preview', true),
    headers := '{"Content-Type":"application/json"}'::jsonb) into rid;
  update cafe_private.alert_config set last_sent_at = now(), last_request_id = rid where id = 1;
  return 'sent';
end $$;
grant execute on function cafe.send_daily_summary(date) to anon, authenticated;

-- 앱에서 연결·설정 (토큰은 저장만, 다시 읽어 갈 수 없음. 빈 값이면 기존 유지)
create or replace function cafe.set_alert_config(p_token text, p_chat_id text, p_enabled boolean, p_hour integer) returns void
language plpgsql security definer set search_path = cafe, public as $$
begin
  if p_hour is not null and (p_hour < 0 or p_hour > 23) then raise exception '시각은 0~23'; end if;
  update cafe_private.alert_config set
    bot_token = coalesce(nullif(trim(p_token), ''), bot_token),
    chat_id = coalesce(nullif(trim(p_chat_id), ''), chat_id),
    enabled = coalesce(p_enabled, enabled),
    send_hour = coalesce(p_hour, send_hour)
  where id = 1;
  -- 필리핀 시각(UTC+8) → UTC 로 예약 갱신
  perform cron.schedule('bahayy-daily-summary', format('0 %s * * *', ((coalesce(p_hour, (select send_hour from cafe_private.alert_config where id = 1)) - 8 + 24) % 24)),
                        'select cafe.send_daily_summary(null)');
end $$;
grant execute on function cafe.set_alert_config(text, text, boolean, integer) to anon, authenticated;

create or replace function cafe.alert_status() returns jsonb
language sql stable security definer set search_path = cafe, public as $$
  select jsonb_build_object(
    'configured', c.bot_token is not null and c.chat_id is not null,
    'enabled', c.enabled, 'hour', c.send_hour,
    'chat_hint', case when c.chat_id is null then null else '…' || right(c.chat_id, 3) end,
    'last_sent_at', c.last_sent_at,
    'last_status', (select status_code from net._http_response r where r.id = c.last_request_id),
    'last_error', (select coalesce(error_msg, case when status_code >= 400 then left(content, 200) end) from net._http_response r where r.id = c.last_request_id))
  from cafe_private.alert_config c where c.id = 1
$$;
grant execute on function cafe.alert_status() to anon, authenticated;

-- 예약: 매일 요약(기본 23시 필리핀) · 고정비 자동 등록(매일 00:05 필리핀)
select cron.schedule('bahayy-daily-summary', format('0 %s * * *', ((select send_hour from cafe_private.alert_config where id = 1) - 8 + 24) % 24), 'select cafe.send_daily_summary(null)');
select cron.schedule('bahayy-recurring-expenses', '5 16 * * *', 'select cafe.post_recurring_expenses()');
