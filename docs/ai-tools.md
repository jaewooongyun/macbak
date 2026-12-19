# AI 도구 추가하기

AI 도구 정보는 `Sources/Macbak/AI/AICatalog.swift`의 `AITool.catalog` 한 곳에만 있습니다. 새 도구를 지원하려면 항목 하나만 더하면 됩니다. 다른 파일은 도구 이름을 모릅니다.

```swift
static let geminiCLI = AITool(
    id: "gemini-cli", name: "Gemini CLI", vendor: .google, symbol: "terminal",
    process: ProcessRule(names: ["gemini"], installPaths: ["/@google/gemini-cli/"], sessions: .rootProcess),
    sessions: SessionLog(root: ".gemini/tmp", fileExtension: "json", layout: .perProject(folder: "chats")),
    footprint: [.home(".gemini")]
)
```

| 필드 | 하는 일 |
|---|---|
| `vendor` | 차트 색과 AI 활동의 제조사 카드 |
| `process` | 프로세스 알아보기 |
| `sessions` | 대화 기록 위치 |
| `jobs` | 백그라운드 작업 |
| `footprint` | 저장 공간 합계 |
| `cleanable` | 정리 후보 |
| `usage` | AI 사용량(5시간·주간 한도)을 읽는 프로그램과 대화 방식 |

- `process`: 앱 번들 이름(`Claude.app`)이 가장 먼저이고, 경로에서 바깥 번들이 이깁니다. 그래서 ChatGPT 앱 안의 `codex`는 ChatGPT로 분류됩니다. node처럼 이름으로는 알 수 없는 런타임은 스크립트 경로로 알아봅니다. 세션은 `argv0`(Claude Code처럼 도우미가 다른 이름을 쓸 때) 또는 `rootProcess`(Gemini처럼 자기 자신을 자식으로 다시 띄울 때)로 셉니다.
- `sessions`: `perProject`는 `root/<프로젝트>/<폴더>/*.ext`이고, 더 깊은 파일(Claude의 서브에이전트 기록)은 따로 셉니다. `anywhere`는 날짜 폴더처럼 깊이와 관계없이 셉니다. 기록이 있으면 "90일 넘은 대화 기록" 후보가 자동으로 생깁니다.
- `cleanable`: `cache`(도구가 다시 만듦, 도구가 꺼져 있을 때만 정리 가능), `download`(다시 내려받음, 골라서 지울 것), `stale(days:)`(며칠 지난 로그·임시 파일), `shared`(여러 도구가 함께 써서 보호).
- `usage`: 계정 이름, 대화 방식(`sdkControl`은 Claude Code의 stream-json 제어 요청, `appServer`는 GPT CLI(`codex`)의 JSON-RPC), 실행 파일 후보, 제조사의 Apple 개발자 팀 ID입니다. 후보는 앞에서부터 보되, 링크를 푼 실제 파일이 그 팀 ID의 Developer ID로 서명돼 있을 때만 그 실제 경로로 실행합니다. 서명이 없는 스크립트나 다른 팀이 서명한 프로그램은 건너뜁니다. 그래서 GPT CLI는 npm 패키지 안의 네이티브 바이너리와, ChatGPT 앱 안의 `bin/codex` 스크립트 대신 그 스크립트가 띄우는 `CodexCLI.app` 안의 프로그램을 적습니다. 앱은 터미널의 PATH를 모르므로 절대 경로로 적습니다. GPT CLI는 훅을 끈 채(`-c features.hooks=false`) 띄웁니다. 이 칸이 있는 도구만 설정의 'AI 사용량'에 계정이 생깁니다.
- 서명 확인과 실행 사이에 같은 사용자 권한의 다른 프로그램이 파일을 바꾸는 경합은 막지 못합니다. 서명 확인은 읽을 때마다 하며, 200 MB 프로그램 하나에 CPU 약 0.2초가 듭니다(2026-12-18 측정).

## AI 사용량 읽기 (2026-12-08)

AI 사용량은 `Sources/Macbak/AI/AIUsage.swift`가 읽습니다. 켠 계정마다 그 도구의 프로그램을 자식 프로세스로 잠깐 띄워 요청 몇 줄을 보내고 답 한 줄만 받습니다. 프로그램이 자기 회사 서버에 묻고, Macbak은 로그인 정보나 대화 내용을 읽지 않습니다.

- 환경은 PATH, HOME, USER, TMPDIR, LANG만 넘깁니다. 시한은 20초이고, 넘기면 끝내고(2초 뒤 강제 종료) 다음 후보로 가지 않습니다.
- 답의 모양이 다르면 숫자를 짐작하지 않고 '읽지 못함'으로 둡니다. '로그인 필요'는 프로그램이 로그인이 없다고 답할 때만 띄웁니다(GPT CLI는 "authentication required" 오류). 그 밖의 오류는 '읽지 못함'이고, 마지막 숫자를 흐리게 남깁니다. 두 요청 모두 각 프로그램에서 실험 단계(experimental)입니다.
- 묻는 때: 창이나 패널이 열려 있거나 이 Mac에서 대화 기록이 바뀌는 동안 2분마다, 창의 리셋 시각 직후, 깨어나거나 잠금을 풀었을 때, 그 밖에는 15분마다입니다. 잠금과 잠자기 중에는 묻지 않습니다. 실패하면 2분부터 두 배씩 기다리고(30분 상한), 갱신 버튼만 그 대기를 넘습니다(계정마다 30초에 한 번).
- Macbak이 띄운 프로그램은 AI 활동의 세션, CPU, 메모리에 세지 않습니다. 실행 중 판정에는 남아 그 도구의 캐시를 정리 후보로 풀지 않습니다.

## 기기 AI 작업 더하기 (2026-11-24)

기기 모델(FoundationModels)을 부르는 기능은 모두 `ModelSlot.shared.run(_:deadline:_:)`을 거칩니다. 앱 전체에서 한 번에 하나씩 돌고, `.high`(줄이 결과를 기다리는 탐색)가 `.low`(디스크 요약, 사람이 누른 묻기)보다 먼저입니다. 모델에게 경로나 명령을 만들게 하지 않고, 코드가 만든 선택지(`@Generable` 열거형) 가운데서 고르게 합니다. 화면에 보이는 문장과 숫자는 코드가 씁니다. 모델에게 주는 지시문은 영어로 씁니다. 정기 정리와 메뉴 막대에서는 새 기기 AI 작업을 부르지 않습니다.
