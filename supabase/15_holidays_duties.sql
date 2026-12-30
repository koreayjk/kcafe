-- ═══════════════════════════════════════════════════════════════
-- 15_holidays_duties.sql — 공휴일 급여 · 직원 담당 · S&R 주문 품목
--  · cafe.holidays: 날짜별 공휴일과 배율 (정기 200% / 특별 130%)
--    그날 일한 시간의 급여에 (배율 − 1)만큼 공휴일 수당이 더해짐
--  · 설정 holiday_unworked_pay = '1' 이면 정기공휴일에 쉬어도 일급 지급
--  · employees.duty_expense / duty_kit: 지출 담당 · 밀키트 담당 (다음 단계 탭에서 사용)
--  · inventory_items.orderable: 재고 탭 '주문요청'에 보이는 품목 (S&R 재료만)
--  여러 번 실행해도 안전합니다.
-- ═══════════════════════════════════════════════════════════════

create table if not exists cafe.holidays(
  date       date primary key,
  name       text not null,
  kind       text not null default 'REGULAR' check (kind in ('REGULAR','SPECIAL')),
  rate       numeric not null default 2 check (rate >= 1 and rate <= 5),
  created_at timestamptz not null default now()
);

-- 2027년 필리핀 공휴일 (사장님 제공 표)
insert into cafe.holidays(date, name, kind, rate) values
  ('2027-01-01','New Year''s Day','REGULAR',2),
  ('2027-03-25','Maundy Thursday','REGULAR',2),
  ('2027-03-26','Good Friday','REGULAR',2),
  ('2027-04-09','Araw ng Kagitingan','REGULAR',2),
  ('2027-05-01','Labor Day','REGULAR',2),
  ('2027-06-12','Independence Day','REGULAR',2),
  ('2027-08-30','National Heroes Day','REGULAR',2),
  ('2027-11-30','Bonifacio Day','REGULAR',2),
  ('2027-12-25','Christmas Day','REGULAR',2),
  ('2027-12-30','Rizal Day','REGULAR',2),
  ('2027-02-06','Chinese New Year','SPECIAL',1.3),
  ('2027-03-27','Black Saturday','SPECIAL',1.3),
  ('2027-08-21','Ninoy Aquino Day','SPECIAL',1.3),
  ('2027-11-01','All Saints'' Day','SPECIAL',1.3),
  ('2027-11-02','All Souls'' Day','SPECIAL',1.3),
  ('2027-12-08','Feast of the Immaculate Conception','SPECIAL',1.3),
  ('2027-12-24','Christmas Eve','SPECIAL',1.3),
  ('2027-12-31','Last Day of the Year','SPECIAL',1.3)
on conflict (date) do nothing;

insert into cafe.app_settings(key, value) values ('holiday_unworked_pay', '0') on conflict (key) do nothing;

alter table cafe.payroll_runs add column if not exists holiday numeric not null default 0;

alter table cafe.employees add column if not exists duty_expense boolean not null default false;
alter table cafe.employees add column if not exists duty_kit boolean not null default false;

alter table cafe.inventory_items add column if not exists orderable boolean not null default true;
-- 한 번만: 시장 재료는 직원이 직접 사므로 주문요청 목록에서 빼고 S&R 재료만 남김
do $$ begin
  if not exists (select 1 from cafe.app_settings where key = 'orderable_seeded') then
    update cafe.inventory_items set orderable = name in
      ('우유','코코아가루','오레오쿠키','오레오크럼블','초코시럽','비스킷','아이스티가루',
       '로투스잼','S&R 브라우니','머핀 (S&R)','S&R 파운드케이크');
    insert into cafe.app_settings(key, value) values ('orderable_seeded', '1');
  end if;
end $$;

grant all on cafe.holidays to anon, authenticated;
alter table cafe.holidays enable row level security;
drop policy if exists allow_all on cafe.holidays;
create policy allow_all on cafe.holidays for all using (true) with check (true);

notify pgrst, 'reload schema';
