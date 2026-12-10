-- ═══════════════════════════════════════════════════════════════
-- 13_trash_trips.sql — 쓰레기 운반(IM센터) 교통비
--  · 직원이 IM센터에서 사진을 찍어 기록 → 급여에 '교통비'로 자동 합산
--  · 1회 금액은 설정 trash_fare (기본 ₱30 = 지프니 ₱15 왕복)
--  · 날짜·시각·금액은 서버가 정함 (직원 기록). 사장님은 빠진 날을 직접 추가 가능
--  · 급여 지급 완료된 기간의 기록은 추가·수정·삭제 불가
-- ═══════════════════════════════════════════════════════════════

create table if not exists cafe.trash_trips(
  id bigint generated always as identity primary key,
  employee_id bigint not null references cafe.employees(id),
  date date not null,
  fare numeric not null default 0,
  photo_path text,
  photo_purged_at timestamptz,
  lat double precision, lng double precision, accuracy_m numeric,
  admin_edit boolean not null default false,   -- 사장님이 직접 추가한 기록 (사진 없음)
  note text,
  created_by bigint references cafe.employees(id),
  created_at timestamptz not null default now()
);
create unique index if not exists trash_trips_emp_date on cafe.trash_trips(employee_id, date);  -- 하루 1회
create index if not exists trash_trips_date_idx on cafe.trash_trips(date);

alter table cafe.payroll_runs add column if not exists transport numeric not null default 0;

create or replace function cafe.trash_trip_guard() returns trigger language plpgsql as $$
declare keep integer; d date; fare_set numeric;
begin
  select nullif(value, '')::numeric into fare_set from cafe.app_settings where key = 'trash_fare';
  fare_set := coalesce(fare_set, 30);
  if tg_op = 'INSERT' then
    new.created_at := now(); new.photo_purged_at := null;
    if coalesce(new.admin_edit, false) then
      if new.date is null or new.date > (now() at time zone 'Asia/Manila')::date then raise exception '날짜를 확인하세요'; end if;
      if new.fare is null or new.fare <= 0 then new.fare := fare_set; end if;
    else
      new.date := (now() at time zone 'Asia/Manila')::date;    -- 직원 기록: 날짜·금액은 서버 기준
      new.fare := fare_set;
      if new.photo_path is null then raise exception '사진이 필요합니다'; end if;
    end if;
  end if;
  d := case when tg_op = 'DELETE' then old.date else coalesce(old.date, new.date) end;
  if exists (select 1 from cafe.payroll_runs p
             where p.employee_id = case when tg_op = 'INSERT' then new.employee_id else old.employee_id end
               and d between p.period_start and p.period_end) then
    -- 지급 완료 기간: 보관기간 지난 사진 정리만 허용
    if not (tg_op = 'UPDATE' and old.photo_path is not null and new.photo_path is null) then
      raise exception '급여 지급이 끝난 기간의 기록입니다';
    end if;
  end if;
  if tg_op = 'INSERT' then return new; end if;
  if tg_op = 'DELETE' then return old; end if;
  -- UPDATE: 금액·메모만 수정 가능, 사진은 보관기간이 지나야 정리
  select nullif(value, '')::integer into keep from cafe.app_settings where key = 'photo_retention_days';
  keep := greatest(30, coalesce(keep, 90));
  if old.photo_path is not null and new.photo_path is null and old.created_at < now() - make_interval(days => keep) then
    new.photo_purged_at := now();
  else
    new.photo_path := old.photo_path; new.photo_purged_at := old.photo_purged_at;
  end if;
  if new.fare is null or new.fare < 0 then new.fare := old.fare; end if;
  new.employee_id := old.employee_id; new.date := old.date; new.created_at := old.created_at; new.admin_edit := old.admin_edit;
  new.lat := old.lat; new.lng := old.lng; new.accuracy_m := old.accuracy_m; new.created_by := old.created_by;
  return new;
end $$;
drop trigger if exists trash_trip_guard on cafe.trash_trips;
create trigger trash_trip_guard before insert or update or delete on cafe.trash_trips
  for each row execute function cafe.trash_trip_guard();

insert into cafe.app_settings(key, value) values ('trash_fare', '30') on conflict (key) do nothing;

-- 권한 + RLS
grant all on cafe.trash_trips to anon, authenticated;
grant all on all sequences in schema cafe to anon, authenticated;
alter table cafe.trash_trips enable row level security;
drop policy if exists allow_all on cafe.trash_trips;
create policy allow_all on cafe.trash_trips for all using (true) with check (true);
