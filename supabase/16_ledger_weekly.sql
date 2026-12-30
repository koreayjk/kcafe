-- ═══════════════════════════════════════════════════════════════
-- 16_ledger_weekly.sql — 공유 장부 · 주간 확정 · 지출 증거사진 · 밀키트
--  · expenses: 증거사진(photo_path), 사장 확정(confirmed_at). 직원이 올린 지출은
--    토요일에 사장이 확정해야 장부에 들어감. 사장·급여·고정비(월세)는 바로 확정.
--  · weekly_confirms: 토~금 일주일치 마감 현금·GCash 확정. 받은 현금은 장부에 매출(+)
--  · ledger_entries: 사장이 직접 넣는 입금(매월 초 큰 돈)·기타 수입/지출
--  · meal_kits / kit_pickups: 밀키트 품목·가격(사장만 봄), 월요일 픽업 사진, 사장 확정 → 지출
--  · ledger_view: 장부 = 확정된 지출(−) + 입금·매출(+). K-Food 앱 본사 화면에서도 읽음
--  여러 번 실행해도 안전합니다.
-- ═══════════════════════════════════════════════════════════════

alter table cafe.expenses add column if not exists photo_path text;
alter table cafe.expenses add column if not exists confirmed_at timestamptz default now();
alter table cafe.expenses add column if not exists confirmed_by bigint references cafe.employees(id);

create table if not exists cafe.meal_kits(
  id         bigint generated always as identity primary key,
  name       text not null,
  name_en    text,
  price      numeric not null default 0,
  active     boolean not null default true,
  sort       integer not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists cafe.kit_pickups(
  id           bigint generated always as identity primary key,
  date         date not null,
  employee_id  bigint references cafe.employees(id),
  items        jsonb not null default '[]'::jsonb,   -- [{id, name, qty, price?}]
  photo_path   text,
  note         text,
  expense_id   bigint references cafe.expenses(id) on delete set null,
  confirmed_at timestamptz,
  confirmed_by bigint references cafe.employees(id),
  created_at   timestamptz not null default now()
);
create index if not exists kit_pickups_date_idx on cafe.kit_pickups(date);

create table if not exists cafe.weekly_confirms(
  id           bigint generated always as identity primary key,
  start_date   date not null,
  end_date     date not null unique,
  days         integer not null default 0,
  cash         numeric not null default 0,      -- 마감에 적힌 현금 합계
  gcash        numeric not null default 0,      -- 마감에 적힌 GCash 합계 (드보라쌤 계좌, 확인만)
  cash_received numeric not null default 0,     -- 직원1이 가져온 현금 → 장부 매출(+)
  note         text,
  confirmed_by bigint references cafe.employees(id),
  confirmed_at timestamptz not null default now(),
  check (end_date >= start_date)
);

create table if not exists cafe.ledger_entries(
  id         bigint generated always as identity primary key,
  date       date not null,
  kind       text not null check (kind in ('DEPOSIT','SALES','OTHER_IN','OTHER_OUT')),
  amount     numeric not null check (amount > 0),
  note       text,
  week_id    bigint unique references cafe.weekly_confirms(id) on delete cascade,
  created_by bigint references cafe.employees(id),
  created_at timestamptz not null default now()
);
create index if not exists ledger_entries_date_idx on cafe.ledger_entries(date);

-- 주간 확정 → 받은 현금을 장부 매출(+)로. 확정 취소(삭제)하면 같이 지워짐.
create or replace function cafe.weekly_to_ledger() returns trigger language plpgsql as $$
begin
  if new.cash_received > 0 then
    insert into cafe.ledger_entries(date, kind, amount, note, week_id, created_by)
    values ((now() at time zone 'Asia/Manila')::date, 'SALES', new.cash_received,
            '카페 매출 ' || to_char(new.start_date, 'MM-DD') || '~' || to_char(new.end_date, 'MM-DD'), new.id, new.confirmed_by);
  end if;
  return new;
end $$;
drop trigger if exists weekly_to_ledger on cafe.weekly_confirms;
create trigger weekly_to_ledger after insert on cafe.weekly_confirms for each row execute function cafe.weekly_to_ledger();

insert into cafe.app_settings(key, value) values ('ledger_start', '2027-01-01') on conflict (key) do nothing;

create or replace view cafe.ledger_view as
  select 'E' || e.id as key, e.date, e.category as kind, -e.amount as amount, e.note, e.created_at
    from cafe.expenses e where e.confirmed_at is not null
  union all
  select 'L' || l.id, l.date, l.kind, case when l.kind = 'OTHER_OUT' then -l.amount else l.amount end, l.note, l.created_at
    from cafe.ledger_entries l;

grant all on cafe.meal_kits, cafe.kit_pickups, cafe.weekly_confirms, cafe.ledger_entries to anon, authenticated;
grant select on cafe.ledger_view to anon, authenticated;
alter table cafe.meal_kits enable row level security;
alter table cafe.kit_pickups enable row level security;
alter table cafe.weekly_confirms enable row level security;
alter table cafe.ledger_entries enable row level security;
drop policy if exists allow_all on cafe.meal_kits;
create policy allow_all on cafe.meal_kits for all using (true) with check (true);
drop policy if exists allow_all on cafe.kit_pickups;
create policy allow_all on cafe.kit_pickups for all using (true) with check (true);
drop policy if exists allow_all on cafe.weekly_confirms;
create policy allow_all on cafe.weekly_confirms for all using (true) with check (true);
drop policy if exists allow_all on cafe.ledger_entries;
create policy allow_all on cafe.ledger_entries for all using (true) with check (true);

-- 공휴일: 10인 미만 사업장이라 쉰 날은 무급 (설정 정리)
delete from cafe.app_settings where key = 'holiday_unworked_pay';

notify pgrst, 'reload schema';
