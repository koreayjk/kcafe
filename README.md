# ☕ Bahayy Cafe

필리핀 카페 원격 관리 웹앱. K-Food(`koreayjk/kfr`) 구조를 그대로 따른 **단일 `index.html`**(바닐라 JS + Supabase) 앱입니다.

## 처음 설정 (1회)
1. K-Food와 **같은 Supabase 프로젝트** → SQL Editor 에서 [`supabase/00_ALL_IN_ONE.sql`](supabase/00_ALL_IN_ONE.sql) 하나만 실행하면 아래 01~10 전부가 순서대로 적용됩니다 (여러 번 실행해도 데이터 유지). 개별 파일:
   - [`supabase/cafe_schema.sql`](supabase/cafe_schema.sql) — 기본 스키마(`cafe` 테이블, 공용 `kfr.supply_requests`, RLS, Storage 버킷 `cafe`, 첫 관리자 계정)
   - [`supabase/02_attendance.sql`](supabase/02_attendance.sql) — 출퇴근 서버 인증(시각·거리·✅를 DB가 결정)
   - [`supabase/03_board.sql`](supabase/03_board.sql) — 게시판 안 읽음 표시·마지막 활동 시각
   - [`supabase/04_inventory.sql`](supabase/04_inventory.sql) — 입출고 장부로 현재고 자동 계산
   - [`supabase/05_kfood_link.sql`](supabase/05_kfood_link.sql) — K-Food 공급요청 상태 흐름·입고 처리 잠금
   - [`supabase/06_sales.sql`](supabase/06_sales.sql) — 마감(카드/기타 결제, 마감자·수정시각)·지출 기록자
   - [`supabase/07_photo_cleanup.sql`](supabase/07_photo_cleanup.sql) — 출근 사진 보관기간(기본 90일) 지난 것만 정리 허용
   - [`supabase/08_field_update.sql`](supabase/08_field_update.sql) — 현장 피드백: 메뉴판·물품 목록·급여·청소 사진·재고 확인·유입 경로
   - [`supabase/09_fixes.sql`](supabase/09_fixes.sql) — 검수 수정: 퇴근 잊은 근무 보호, 공급요청 시작 상태 고정, 판매 재고 차감 DB 처리
   - [`supabase/10_test_mode.sql`](supabase/10_test_mode.sql) — 직원 모드(테스트) 전용 공간 `cafe_test` (실행 후 Exposed schemas 에 `cafe_test` 추가)
   - [`supabase/11_owner_tools.sql`](supabase/11_owner_tools.sql) — 현금 차액·차액 사유, 품목 단가(메뉴 원가·마진), 고정비 매달 자동 등록
   - [`supabase/12_daily_alert.sql`](supabase/12_daily_alert.sql) — 매일 요약 텔레그램 알림(pg_cron·pg_net), 고정비 자동 등록 예약. 봇 토큰은 비공개 스키마 `cafe_private` 에만 저장
   - [`supabase/13_trash_trips.sql`](supabase/13_trash_trips.sql) — 쓰레기 운반(IM센터) 교통비: 직원 사진 기록(하루 1회, 금액·날짜는 서버가 결정) → 급여 '교통비'로 자동 합산, 지급 완료 기간은 잠금
   - [`supabase/14_kakao_alert.sql`](supabase/14_kakao_alert.sql) — 매일 요약을 카카오톡 "나에게 보내기"로 받기(텔레그램과 선택). http 확장 사용, 카카오 토큰은 `cafe_private` 에만 저장·서버가 자동 갱신, 200자 단위로 나눠 전송
   - [`supabase/15_holidays_duties.sql`](supabase/15_holidays_duties.sql) — 공휴일 급여(정기 200% · 특별 130%, 2027년 공휴일 등록), 직원 담당(지출 · 밀키트), 재고 주문요청은 S&R 품목만
   - [`supabase/16_ledger_weekly.sql`](supabase/16_ledger_weekly.sql) — 공유 장부(입금 · 카페 매출 · 확정된 지출, K-Food 본사 화면에서 읽기), 토요일 주간 확정(토~금 현금 · GCash), 지출 증거사진, 밀키트 픽업 · 가격
2. **Integrations → Data API → Settings → Exposed schemas** 에 `cafe`, `cafe_test` 추가 (`kfr` 도 유지)
3. 앱 접속 → `사장` / PIN `0000` 로그인 → **관리** 탭에서 PIN 변경, 직원 추가
4. 매장 안에서 **관리 → 📍 지금 위치를 매장 좌표로 등록** (출근 지오펜스 기준점, 기본 반경 100m)
5. GitHub → Settings → Pages → Source: **GitHub Actions** (main 푸시 시 자동 배포, HTTPS라 카메라·GPS 사용 가능)

## 로고 / 색
- 로고: `logo.png` (하늘색 버섯집). `index.html` 의 `const LOGO` 로 지정
- 색: 로고 하늘색(#B7E4F7)에서 뽑은 `:root` 의 `--accent*` 값

## 빌드 진행
| 단계 | 내용 | 상태 |
|---|---|---|
| 1 | SQL · 로그인(직원+PIN, role 분기) · 탭 라우팅 · 두 스키마 연결 | ✅ |
| – | 대시보드(오늘 매출·근무 중·저재고·승인 대기·미해결 글), 관리(직원·매장 좌표·반경) | ✅ |
| 2 | 출퇴근(사진+GPS+서버시각) · 근태 | ✅ |
| 3 | 게시판 + 댓글 + 대시보드 피드 | ✅ |
| 4 | 재고(입출고·저재고) + 주문요청 + 공급요청 승인 | ✅ |
| 5 | K-Food 연동 (`kfr.supply_requests` + K-Food 앱 ☕카페 UI + 배송완료 → 입고 처리) | ✅ |
| 6 | 마감/매출 · 일별 매출 · 메뉴 순위 · 월별 보고서 · 메뉴/지출 관리 | ✅ |
| + | 출근 사진 자동 정리(기본 90일, 관리 탭에서 변경·즉시 정리) | ✅ |
| 8 | 현장 피드백: 로고·색, 메뉴판 전체(+모조스·감자튀김·바하이 세트), 쿠폰 무료 음료, 유입 경로, 지출 분류, 물품 신청(분류·세부 그룹·직원도 품목 추가), 판매→재고 자동 차감, 퇴근 전 재고 확인, 퇴근 전 청소 사진, 급여 자동 계산(일급·근무시간표·지각/조퇴 차감·15일/말일 지급·급여 기록지 인쇄) | ✅ |
| + | 사장 화면 '👀 직원 모드': 직원 화면을 테스트 공간(cafe_test)에서 그대로 연습 — 실제 데이터·K-Food 에 반영 안 됨, 🔄 테스트 초기화 | ✅ |

| + | 사장님 도구: 매일 저녁 텔레그램 요약, 현금 차액 추적(일별·월 누적·연속 부족 경고·마감자별·차액 사유), 메뉴별 원가·마진, 고정비 자동 등록 | ✅ |

> `10_test_mode.sql` 은 cafe_schema~09, 11 을 `cafe_test` 로 바꾼 복사본입니다. 실제 스키마를 바꾸는 SQL 을 새로 추가하면 이 파일도 다시 만들어 실행해야 합니다.

기획 전체는 인수인계 문서(Bahay Cafe 관리 프로그램 — 기획 & 인수인계 MD v2) 참고.
