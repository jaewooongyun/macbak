<img src="docs/icon.png" alt="Macbak 앱 아이콘. 사용량만큼 칠한 링을 수영 튜브처럼 낀 찹쌀떡 캐릭터" width="128">

# Macbak

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/glance-dark.png">
  <img src="docs/screenshots/glance-light.png" alt="한눈에 화면. BPM으로 뛰는 심장과 CPU·GPU·메모리 압력 활동 링, 메모리·디스크·AI 카드, Claude와 GPT의 사용량 카드, 정기 정리 카드" width="880">
</picture>

내 Mac의 상태를 한눈에 보는 macOS 앱입니다. 디스크와 메모리, AI 도구 사용량을 실시간으로 보여 주고 쌓인 캐시 가운데 지워도 되는 것만 골라 정리합니다. 이름은 한국어 "맥박"을 영문으로 적은 것입니다.

## 할 수 있는 일

- 맥박은 CPU, GPU, 메모리 압력 가운데 가장 바쁜 값을 박동수(BPM)로 바꾼 것입니다. 모두 쉬면 60, 하나라도 꽉 차면 120입니다.
- 디스크 정리는 Xcode와 앱 캐시, 로그, 시뮬레이터, 프로젝트의 빌드 산출물과 `node_modules`, AI 도구 캐시를 검사해 "지워도 되는 것", "골라서 지울 것", "지우면 안 되는 것"으로 나눕니다.
- 메모리 정리는 아무도 쓰지 않는 시뮬레이터를 끕니다. 안 쓰는 앱이나 주인 없는 개발 도구, 오래 쉬는 AI 세션은 골라서 끝냅니다.
- iOS 말고도 Android, 웹·서버, Python, Rust, 컨테이너, 로컬 AI 같은 작업 환경을 알아보고 해당하는 항목만 보여 줍니다.
- 규칙으로 판단하지 못한 폴더는 기기 AI(macOS 26 이상)에게 물어볼 수 있습니다. 정리 대상이 되려면 사람이 승인해야 합니다.
- AI 활동 화면에서 Claude Code, GPT CLI, Gemini CLI 같은 도구의 세션과 CPU, 메모리, 저장 공간을 제조사별로 볼 수 있습니다.
- 설정에서 켜면 Claude와 GPT의 AI 사용량(5시간·주간 한도를 쓴 비율)을 메뉴 막대, 패널, 한눈에, AI 활동에 보여 줍니다.
- 메뉴 막대에서 상태를 보고 다시 생기는 캐시를 버튼 하나로 지웁니다. 정기 정리를 켜면 정해진 시각마다 이 캐시를 지웁니다.
- 메뉴 막대 항목이 보이는 동안 Dock의 '종료'나 ⌘Q는 창만 닫고 Macbak은 메뉴 막대에서 계속 돕니다. 완전히 끝내려면 패널의 '종료'를 누릅니다.

정리는 휴지통을 거치지 않아 되돌릴 수 없습니다. 그래서 지우기 전에 함께 사라지는 데이터를 보여 주고 쓰는 중이거나 확인할 수 없는 것은 지우지 않습니다.

## 화면

맥박 링은 값만큼 차고 BPM 박자로 뜁니다. 창이 보일 때만 움직이고 "동작 줄이기"를 켜면 멈춥니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/pulse-dark.gif">
    <img src="docs/screenshots/pulse-light.gif" alt="한눈에 화면의 맥박 카드. 세 활동 링에 빛 띠가 흐르고 심장과 링 끝점이 BPM 박자로 뛴다" width="720">
  </picture>
</p>

왼쪽은 디스크 화면(정리 목록은 예시 데이터), 오른쪽은 메뉴 막대 패널입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/disk-dark.png">
    <img src="docs/screenshots/disk-light.png" alt="디스크 화면. 용량 막대, 기기 AI 탐색 진행, 종류별로 접힌 정리 후보" width="520">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menubar-dark.png">
    <img src="docs/screenshots/menubar-light.png" alt="메뉴 막대 패널. 세 겹 활동 링과 CPU·GPU·메모리 숫자, 메모리, 디스크, Claude 5시간·주간과 GPT 한도 사용량 막대, 즉시 정리" width="270">
  </picture>
</p>

AI 활동 화면은 도구별 CPU 사용량과 세션, 켠 계정의 사용량을 보여 줍니다. 그림의 사용량은 예시 데이터입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ai-activity-dark.png">
    <img src="docs/screenshots/ai-activity-light.png" alt="AI 활동 화면. 제조사별 CPU 그래프와 5시간·주간 사용량을 담은 도구 카드" width="800">
  </picture>
</p>

## 설치

Apple silicon Mac과 macOS 14 이상이 필요합니다. Liquid Glass 디자인은 macOS 26 이상에서 보입니다. 기기 AI는 macOS 26 이상에서 Apple Intelligence를 쓸 수 있을 때만 동작합니다.

1. [Releases](../../releases/latest)에서 `Macbak-<버전>.dmg`를 받습니다.
2. DMG를 열어 Macbak을 Applications 폴더로 끌어 놓습니다.
3. 공증하지 않은 앱이라 처음 열 때 macOS가 막습니다. 시스템 설정의 개인정보 보호 및 보안에서 "그래도 열기"를 누릅니다.

그다음 업데이트는 앱 안에서 받습니다. 0.1.0은 업데이트 기능이 없어서 새 버전을 한 번 직접 받아야 합니다.

소스에서 빌드한 앱은 업데이트를 확인하지 않습니다.

```bash
bash scripts/build-app.sh    # dist/Macbak.app 빌드
bash scripts/make-dmg.sh     # dist/Macbak-<버전>.dmg 만들기
open dist/Macbak.app
```

## 개인정보

검사와 기기 AI 판단은 모두 이 Mac 안에서 합니다. 검사 결과나 파일 정보는 밖으로 보내지 않습니다.

- 프로세스는 이름, 실행 경로, `argv[0]`만 읽습니다. node 같은 런타임은 스크립트 경로 하나를 더 읽고 비밀값이 있을 수 있는 나머지 인자는 읽지 않습니다.
- AI 대화 기록은 파일 이름과 수정 시각만 보고 내용은 열지 않습니다. Claude Code 세션 파일은 상태를 적은 칸만 읽습니다.
- 기기 AI는 항목의 이름, 크기, 날짜만 보고 파일 내용은 읽지 않습니다.
- 인터넷 연결은 두 가지뿐입니다. 업데이트를 확인하고 받을 때 GitHub에 접속합니다. AI 사용량을 켠 계정은 그 도구의 프로그램(Claude Code · GPT CLI)이 자기 회사 서버에 남은 한도를 묻습니다. AI 사용량은 계정마다 기본으로 꺼져 있습니다.
- AI 사용량을 읽을 때 Macbak은 로그인 정보와 대화 내용을 읽지 않습니다. 프로그램이 이미 로그인한 정보를 그대로 쓰고, 묻는 동안 대화 기록은 남지 않습니다.

## 문서

자세한 동작과 판정 규칙은 `docs/`에 있습니다.

- [화면과 맥박](docs/screens.md)
- [정리](docs/cleanup.md)
- [메뉴 막대](docs/menubar.md)
- [AI 도구 추가하기](docs/ai-tools.md)
- [개발 기록](docs/development.md)

테스트는 `swift test`로 돌립니다.
