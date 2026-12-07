<img src="docs/icon.png" alt="Macbak 앱 아이콘. 사용량만큼 칠한 링을 수영 튜브처럼 낀 찹쌀떡 캐릭터" width="128">

# Macbak

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/glance-dark.png">
  <img src="docs/screenshots/glance-light.png" alt="한눈에 화면. BPM으로 뛰는 심장과 CPU·GPU·메모리 압력 활동 링, 메모리·디스크·AI·정기 정리 카드" width="880">
</picture>

내 Mac의 상태를 한눈에 보는 macOS 앱입니다. 디스크와 메모리, AI 도구 사용량을 실시간으로 보여 주고 쌓인 캐시는 이 Mac을 직접 검사해 지워도 되는 것만 골라 정리합니다. 이름은 한국어 "맥박"을 영문으로 적은 것입니다.

## 할 수 있는 일

- 맥박은 CPU, GPU, 메모리 압력 가운데 가장 바쁜 자원을 박동수로 바꾼 값입니다. 모두 쉬면 60, 하나라도 꽉 차면 120입니다. 세 자원은 활동 링으로 보여 주고, 링마다 최근 1분 최고치를 짧은 눈금으로 남깁니다. 심장은 실제 BPM 박자로 뜁니다.
- 디스크 정리는 Xcode 캐시, 앱 캐시와 로그, 기기 지원 파일, 시뮬레이터, AI 도구 캐시를 검사해 "지워도 되는 것", "골라서 지울 것", "지우면 안 되는 것"으로 나눕니다. 묶음 안은 Xcode 빌드 캐시, AI 도구, 앱 캐시·로그 같은 종류로 접어 보여 줍니다.
- 디스크 화면을 열면 홈 폴더의 프로젝트까지 검사해(3~4분) 표준 위치 밖 Xcode 빌드 캐시, git이 무시하는 빌드 산출물, 오래 안 쓴 `node_modules`, 끝난 AI 작업의 임시 파일, 시뮬레이터 런타임도 찾습니다. 표준 위치 밖 Xcode 빌드 캐시는 바로 지워도 되는 것만 미리 체크하고 나머지는 직접 골라야 지웁니다.
- 메모리 정리는 아무도 쓰지 않는데 켜진 채 남은 시뮬레이터를 끕니다. 쓰지 않는 앱, 주인 없이 남은 개발 도구, 오래 쉬는 AI 세션은 직접 골라 끝냅니다. 앱 메모리에는 앱이 띄운 보조 프로세스도 더합니다. 지금 쓰는 앱은 건드리지 않습니다.
- iOS 개발용 Mac만이 아니라 Android, 웹·서버, Python, Rust, 컨테이너, 로컬 AI, 게임 엔진, 디자인·영상 도구를 쓰는 Mac도 검사합니다. 이 Mac에서 하는 작업을 표지 폴더와 앱 이름으로 알아보고, 해당하지 않는 영역은 보이지 않습니다. Docker 디스크처럼 도구가 직접 지워야 하는 큰 항목은 보호하고 공간을 되찾는 명령을 보여 줍니다. 메모리 화면은 켜진 가상 머신과 에뮬레이터를 보여 줍니다.
- 기기 AI(macOS 26 이상)는 규칙이 판단하지 못한 폴더를 사람이 물으면 살펴봅니다. 기기 AI가 다시 만들어지는 것으로 본 폴더도 사람이 승인해야 고를 수 있게 되고, 승인한 규칙은 설정에서 철회합니다.
- 설정의 "정리 기준"에서 항목마다 얼마나 오래 쓰지 않아야 정리할지 고릅니다.
- AI 활동 화면은 Claude Code, Codex, Gemini CLI 같은 도구의 세션과 CPU, 메모리, 저장 공간을 제조사별로 보여 줍니다.
- 메뉴 막대 아이콘은 부하를 채운 링과 BPM을 보여 줍니다. 패널에서는 세 겹 링과 숫자로 상태를 바로 보고, 다시 생기는 캐시는 즉시 정리의 버튼 하나로 지웁니다.
- 정기 정리를 켜 두면 정해진 시각마다 검사하고 다시 생기는 캐시만 지웁니다.
- 화면에 늘 띄워 두던 설명은 제목 옆 ⓘ를 누르면 볼 수 있습니다.
- 새 버전이 나오면 하루 안에 알려 주고 설치할지 묻습니다. 설정에서 자동 설치를 켤 수 있습니다.

정리는 휴지통을 거치지 않고 바로 지우므로 되돌릴 수 없습니다. 그래서 지울 목록과 함께 사라지는 데이터를 먼저 보여 주고 지우기 직전에 줄마다 다시 확인합니다. 쓰는 중이거나 확인할 수 없는 것은 지우지 않습니다.

## 화면

맥박 링은 값만큼 차고, 값이 클수록 빛 띠가 빨리 흐르며, 끝점이 BPM 박자로 맥동합니다. 움직임은 창이 보일 때만 돌고 "동작 줄이기"를 켜면 멈춥니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/pulse-dark.gif">
    <img src="docs/screenshots/pulse-light.gif" alt="한눈에 화면의 맥박 카드. 세 활동 링에 빛 띠가 흐르고 심장과 링 끝점이 BPM 박자로 뛴다" width="720">
  </picture>
</p>

디스크 화면(왼쪽)은 정리 후보를 세 묶음으로 나누고 묶음 안을 종류로 접어 보여 주고, 메뉴 막대 패널(오른쪽)은 한눈에 화면을 줄여 담습니다. 디스크 화면의 정리 목록은 예시 데이터입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/disk-dark.png">
    <img src="docs/screenshots/disk-light.png" alt="디스크 화면. 용량 막대, 기기 AI 탐색 진행, 종류별로 접힌 정리 후보" width="520">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menubar-dark.png">
    <img src="docs/screenshots/menubar-light.png" alt="메뉴 막대 패널. 세 겹 활동 링과 CPU·GPU·메모리 숫자, 메모리, 디스크, AI 활동, 즉시 정리" width="270">
  </picture>
</p>

AI 활동 화면은 실행 중인 AI 도구의 CPU 사용량을 제조사별로 쌓아 그리고 도구마다 세션과 최근 대화 수를 보여 줍니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ai-activity-dark.png">
    <img src="docs/screenshots/ai-activity-light.png" alt="AI 활동 화면. 제조사별 CPU 그래프와 도구 카드" width="800">
  </picture>
</p>

## 설치

Apple silicon Mac과 macOS 14 이상이 필요합니다. Liquid Glass 디자인은 macOS 26 이상에서 보이고 기기 AI가 캐시를 판단하는 기능은 macOS 26 이상에서 Apple Intelligence를 쓸 수 있을 때만 동작합니다.

1. [Releases](../../releases/latest)에서 `Macbak-<버전>.dmg`를 받습니다.
2. DMG를 열어 Macbak을 Applications 폴더로 끌어 놓습니다.
3. 공증하지 않은 앱이라 처음 열 때 macOS가 한 번 막습니다. 그때는 시스템 설정의 개인정보 보호 및 보안에서 "그래도 열기"를 누릅니다.

그다음부터는 앱 안에서 업데이트합니다. 0.1.0에는 업데이트 기능이 없으므로 0.1.0을 쓰고 있다면 새 버전을 한 번 직접 받아 설치합니다.

소스에서 직접 빌드할 수도 있습니다. 직접 빌드한 앱은 업데이트를 확인하지 않습니다.

```bash
bash scripts/build-app.sh    # dist/Macbak.app 빌드
bash scripts/make-dmg.sh     # dist/Macbak-<버전>.dmg 만들기
open dist/Macbak.app
```

## 개인정보

검사와 기기 AI 판단은 모두 이 Mac 안에서 하고 검사 결과와 파일 정보는 밖으로 보내지 않습니다.

- 프로세스는 이름, 실행 경로, `argv[0]`만 읽습니다. 업데이트로 실행 파일이 바뀌어 실행 경로를 읽을 수 없는 프로세스는 시작할 때의 실행 경로를 대신 읽습니다. node 같은 런타임일 때만 스크립트 경로 하나를 더 읽고 비밀값이 들어 있을 수 있는 나머지 인자는 읽지 않습니다. 메모리 화면의 보조 프로세스 합산, 개발 도구와 AI 세션 판정은 인자를 전혀 읽지 않고 실행 경로, 실행 이름, 부모·그룹·소유자, 시작 시각, 메모리와 CPU 시간만 씁니다.
- AI 대화 기록은 파일 이름과 수정 시각만 읽고 내용은 열지 않습니다. 백그라운드 작업은 `state.json`의 `state` 값 하나만 읽습니다. Claude Code 세션 파일은 상태를 적은 칸(pid, 시작 시각, 상태, 갱신 시각, 종류, 작업, 이름)만 읽고 그 옆의 `.key` 파일은 열지 않습니다. 세션 이름은 화면에만 보이고 기록에 남지 않습니다.
- 기기 AI는 항목의 이름, 크기, 날짜만 보고 파일 내용은 읽지 않습니다. 캐시 위치 밖의 폴더는 사람이 물을 때만 봅니다.
- 사용 여부를 확인할 수 없으면 "안 쓴다"고 가정하지 않고 보호합니다. 창이 가려졌다가 다시 보일 때도 실행 목록을 새로 읽은 뒤에야 판정합니다.
- 업데이트를 확인하고 내려받을 때만 GitHub의 배포 위치에 접속하고 이 Mac의 정보는 보내지 않습니다.

## 문서

자세한 동작과 판정 규칙은 `docs/`에 있습니다.

- [화면과 맥박](docs/screens.md)은 화면마다 무엇을 보여 주는지와 맥박을 계산하는 방법을 설명합니다.
- [정리](docs/cleanup.md)는 대상별 판정 기준과 정리 기준 설정, 확장 검사, 누구나 쓰는 정리(작업 환경·디스크 요약·기기 AI 규칙), 안전 장치, 메모리와 휴지통 정리, 정기 정리를 설명합니다.
- [메뉴 막대](docs/menubar.md)는 표시 조합과 패널 구성을 설명합니다.
- [AI 도구 추가하기](docs/ai-tools.md)는 새 AI 도구를 카탈로그 항목 하나로 지원하는 방법과 기기 AI 작업을 더할 때 지킬 것을 설명합니다.
- [개발 기록](docs/development.md)에는 디자인 기준, 성능 측정, 검증 기록, 코드 구조가 있습니다.

테스트는 `swift test`로 돌립니다.
