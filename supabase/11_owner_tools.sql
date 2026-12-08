-- ════════════════════════════════════════════════════════════════
--  Bahayy Cafe — 11: 사장님 도구 (10_test_mode.sql 다음에 실행)
--  여러 번 실행해도 안전합니다.
--   1) 현금 차액 계산 함수 (마감의 메뉴 합계 vs 실제 수입)
--   2) 품목 구매 단가 → 메뉴별 원가·마진
--   3) 고정비(월세·인터넷 등) 매달 자동 등록
-- ════════════════════════════════════════════════════════════════

-- 1) 마감 1건의 차액 = (현금 + GCash + 카드) − 메뉴 판매 합계. 음수 = 부족
create or replace function cafe.closing_menu_total(p_items jsonb) returns numeric
language sql immutable as $$
  select coalesce(sum(case when jsonb_typeof(value) = 'object'
                           then coalesce((value->>'q')::numeric, 0) * coalesce((value->>'p')::numeric, 0)
                           else 0 end), 0)
    from jsonb_each(coalesce(p_items, '{}'::jsonb)) where left(key, 1) <> '_'
$$;
create or replace function cafe.closing_diff(c cafe.closings) returns numeric
language sql stable as $$
  select coalesce(c.cash, 0) + coalesce(c.gcash, 0) + coalesce(c.card, 0) - cafe.closing_menu_total(c.items)
$$;
-- 마감 저장 때 차액 사유 (차액이 있을 때만 입력)
alter table cafe.closings add column if not exists diff_reason text;

-- 2) 품목 구매 단가 (단위 1개당 ₱) — 메뉴 원가 = Σ(사용량 × 단가)
alter table cafe.inventory_items add column if not exists unit_cost numeric;

-- 3) 고정비
create table if not exists cafe.recurring_expenses(
  id bigint generated always as identity primary key,
  category text not null default 'RENT',
  amount numeric not null default 0,
  note text,
  day_of_month integer not null default 1 check (day_of_month between 1 and 31),
  active boolean not null default true,
  created_by bigint references cafe.employees(id),
  created_at timestamptz not null default now()
);
alter table cafe.expenses add column if not exists recurring_id bigint references cafe.recurring_expenses(id) on delete set null;
create index if not exists expenses_recurring_idx on cafe.expenses(recurring_id, date);

-- 이번 달 지급일이 지난 고정비를 지출에 등록 (같은 달 두 번 들어가지 않음). 등록한 건수 반환.
create or replace function cafe.post_recurring_expenses() returns integer
language plpgsql as $$
declare
  d date := (now() at time zone 'Asia/Manila')::date;
  m date := date_trunc('month', d)::date;
  last_day integer := extract(day from (m + interval '1 month - 1 day'))::integer;
  r record; due date; n integer := 0;
begin
  perform pg_advisory_xact_lock(hashtext('recurring:' || m::text));
  for r in select * from cafe.recurring_expenses where active loop
    due := m + (least(r.day_of_month, last_day) - 1);
    if due <= d and not exists (select 1 from cafe.expenses e where e.recurring_id = r.id and e.date >= m and e.date < (m + interval '1 month')::date) then
      insert into cafe.expenses(date, category, amount, note, recurring_id, created_by)
      values (due, r.category, r.amount, coalesce(r.note, '') || ' (고정비 자동)', r.id, r.created_by);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
grant execute on function cafe.post_recurring_expenses() to anon, authenticated;

-- 권한 + RLS (새 테이블)
grant all on cafe.recurring_expenses to anon, authenticated;
grant all on all sequences in schema cafe to anon, authenticated;
alter table cafe.recurring_expenses enable row level security;
drop policy if exists allow_all on cafe.recurring_expenses;
create policy allow_all on cafe.recurring_expenses for all using (true) with check (true);
