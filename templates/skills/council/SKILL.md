---
name: council
description: "되돌리기 어려운 설계·기술 선택이나 중대한 코드 리뷰처럼, 독립된 LLM(Claude·Codex)의 교차 검토가 도움이 될 때 실행을 제안한다. 사용자가 'council 돌려줘', '여러 LLM 의견 들어보자'라고 하면 실행한다. 몇 분과 많은 토큰이 들어 사소한 결정에는 쓰지 않는다. (council, cross-review by multiple LLMs)"
argument-hint: "<topic> [-m debate|adversarial|pipeline] [-r rounds]"
allowed-tools: Bash(aib council *), Read, Write
aib_version: "1.1"
upstream: "aib council"
growth_origin: "manual"
---

# LLM Council — 멀티라운드 교차 리뷰

Claude Code와 Codex CLI(모델과 effort는 각 CLI의 기본값)가 같은 주제를 두고 여러 라운드 토론한 뒤 합의안을 낸다. Gemini는 기본에서 빠져 있고 `--gemini`로 넣는다.

## 언제

- 되돌리기 어려운 설계·기술 선택(예: 이벤트 버스를 Kafka와 Pulsar 중 하나로), 여러 배럭·사용자에게 영향을 주는 규칙·형식 변경
- 한 모델이 놓칠 수 있는 중대한 코드 리뷰
- 사용자가 "council 돌려줘", "여러 LLM 의견 들어보자"라고 할 때

사용자가 요청하지 않았으면 먼저 한 줄로 제안하고("이 결정은 council로 교차 검토할 만합니다 — 몇 분과 토큰이 듭니다. 돌릴까요?") 동의를 받은 뒤 실행한다. 주제가 없으면 먼저 묻는다.

## 실행

```bash
aib council -o sessions/<세션ID>.council-<주제>.md "REST vs gRPC for internal service mesh"
aib council -m adversarial -r 3 -o sessions/<세션ID>.council-<주제>.md "Kafka vs Pulsar for event streaming"
aib council -m pipeline -o sessions/<세션ID>.council-<주제>.md "ClickHouse 마이그레이션 전략"
```

- 결과 파일은 세션 파일 옆에 둔다(`-o`). 끝나면 그 파일을 읽어 요약하고 세션 `## Log`에 경로를 적는다.
- **Claude Code**: 몇 분 걸리고 명령 실행은 기본 2분에 끊긴다. 백그라운드로 실행하고 끝났다는 알림을 기다린다.
- **Codex**: 기본 샌드박스(`workspace-write`) 안에서는 Claude 참가자가 로그인 정보를 읽지 못해 `Not logged in`으로 빠진다. 샌드박스 밖 실행 승인을 요청해 실행한다. 승인을 요청할 수 없으면(승인 정책 `never`) 사용자에게 터미널에서 같은 명령을 직접 실행하도록 안내한다.

## 결과 읽기

| 종료 코드 | 뜻 | 보고 |
|-----------|----|------|
| 0 | 합의안이 나옴 | 합의안과 남은 이견을 요약 |
| exit 2·3 | 유효한 응답이 2개 미만이라 합의 불가 | 합의로 보고하지 않는다. 받은 응답만 참고로 전하고, 빠진 참가자와 이유(로그인·사용 한도·시간 초과)를 알린다 |
| 그 밖 | 실행 오류 | 오류를 그대로 알린다 |

## Modes

| Mode | 동작 | When |
|------|------|------|
| `debate` (default) | Claude+Codex 병렬 → 교차 리뷰 → 합의 (`--gemini` 시 3자 토론) | 일반 결정 |
| `adversarial` | 매 라운드 반대론자 1명 순환 — 반증할 원자료·검사·다른 가설을 낸다 | 그룹 사고 회피 필요 |
| `pipeline` | Claude(plan/impl) → Codex(review), `--gemini` 시 Gemini(plan) | 역할 분담 명확한 작업 |

## Outputs

- `stdout`: 라운드별 응답 + 최종 합의안
- `-o FILE`: 마크다운으로 저장
- `--json`: manifest + synthesis 구조화 출력 (자동화용)

## Constraints

- Claude·Codex CLI가 설치·로그인되어 있어야 한다(`--gemini`면 Gemini CLI도).
- 참가자 기본 타임아웃 300초(큰 주제는 `--timeout`으로 늘린다).
- 여러 라운드는 토큰 비용이 크다 — 사소한 결정에는 쓰지 않는다.

## Why This Skill Exists in ai-barracks

"성장하는 배럭"은 한 모델의 의견에 갇히지 않아야 한다. council은 배럭이 자기 고집(model bias)을 다른 모델의 시각으로 검증하는 도구다. 도메인 중립적이고 모든 배럭에서 재사용할 수 있어 첫 기본 스킬이 되었다.

## See Also

- 스킬 구조: [docs/rfcs/v1.1-skills.md](https://github.com/ai-barracks/ai-barracks/blob/main/docs/rfcs/v1.1-skills.md)
- 기본 스킬 갱신·발동: [docs/rfcs/v1.11-default-skills.md](https://github.com/ai-barracks/ai-barracks/blob/main/docs/rfcs/v1.11-default-skills.md)
