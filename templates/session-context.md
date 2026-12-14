<!-- AIB:OWNERSHIP — [RECORD] 에이전트가 세션 중 기록하는 파일. 세션 종료 후 수정 금지 (영구 보존). -->
# Session: {{SESSION_ID}}

- **Client**: {{CLIENT_NAME}}
- **Started**: {{STARTED}}
- **Ended**: (active)
- **Status**: active
- **Task**: {{TASK}}
- **Done**: (pending)
- **Check**: (pending)
- **Continues**: (없음)

## Log
<!-- Append-only Veritable Records aka 'Silok'. 의미있는 작업 단위마다 기록. 매 턴마다 기록하지 않는다. -->
<!-- Format: - [HH:MM] <사용자 요청 요약> → <수행 결과/상태> -->

## Decisions
<!-- 이 세션에서 내린 주요 결정 -->

## Blockers
<!-- 해소되지 않은 블로커 -->

## Corrections
<!-- 사용자의 교정. 원문이 아니라 요지. 같은 취지 2회면 규칙 제안 -->
<!-- Format: - [HH:MM] 조건: <언제> / 행동: <무엇을 하라·하지 말라> (→ 이번 조치) -->

## Retries
<!-- 실패 → 원인 분석 → 수정 시도 기록. 같은 실수 반복 방지. -->
<!-- Format: - [HH:MM] <실패> → 원인: <분석> → 수정: <시도> → 결과: <성공/실패> -->

## Wiki Extractions
<!-- 세션 중/종료 시 작성. wiki, RULES.md 갱신 내역을 모두 기록 -->
<!-- 갱신 없으면 분류별 사유 기술. 단순 "(없음)" 금지 -->
<!-- Format: - {파일} — {내용 한 줄 요약} -->
<!-- 예: (없음 — wiki: 단순 오타 수정 / RULES: 교정·실패 없음 / SOUL: 해당 없음) -->

## Identity Suggestions
<!-- SOUL.md 변경 제안이 있으면 여기에 기록. 에이전트가 SOUL.md를 직접 수정하지 않는다. -->
<!-- 조건: 동일 도메인 3회+ 반복, 사용자 피드백 2회+ 일관, Expertise 미스매치 -->
<!-- Format: - Expertise에 "{영역}" 추가 제안 — 근거: {사유} -->
