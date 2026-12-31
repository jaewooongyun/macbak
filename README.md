<img src="docs/icon.png" alt="Macbak 앱 아이콘. 사용량만큼 칠한 링을 수영 튜브처럼 낀 찹쌀떡 캐릭터" width="128">

# Macbak

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/glance-dark.png">
  <img src="docs/screenshots/glance-light.png" alt="한눈에 화면. CPU·GPU·메모리 압력 활동 링, 메모리·디스크 카드, Claude·GPT 사용량 카드와 AI 카드" width="880">
</picture>

내 Mac의 상태를 한눈에 보는 macOS 앱입니다. 디스크와 메모리, AI 도구 사용량을 실시간으로 보여 주고 쌓인 캐시 가운데 지워도 되는 것만 골라 정리합니다. 이름은 한국어 "맥박"을 영문으로 적은 것입니다.

## 할 수 있는 일

- CPU, GPU, 메모리 압력과 메모리, 디스크, AI 사용량을 한 화면에서 봅니다.
- 메모리 지도로 메모리를 많이 쓰는 프로그램을 찾고 쓰지 않는 시뮬레이터와 앱을 끝냅니다. 브라우저는 큰 페이지만 끊거나 탭을 골라 닫습니다.
- 캐시와 빌드 산출물, 시뮬레이터를 검사해 지워도 되는 것만 골라 정리합니다. 공간 지도로 디스크를 어디에 썼는지 봅니다.
- Claude Code, GPT CLI 같은 AI 도구의 세션과 CPU, 저장 공간, 사용량 한도를 봅니다.
- Claude Code와 GPT CLI의 새 버전에서 바뀐 핵심을 한국어 카드로 봅니다. 요약은 켰을 때만 이 Mac의 Claude Code가 씁니다.
- 메뉴 막대에서 상태를 보고 캐시를 바로 지우거나 정해진 시각마다 지웁니다. 아이콘에 마우스를 올리면 무엇을 뜻하는지 보여 줍니다.
- 앱 안에서 업데이트를 받고 문제 보고로 GitHub 이슈를 올립니다.

정리는 휴지통을 거치지 않아 되돌릴 수 없습니다. 그래서 지우기 전에 함께 사라지는 데이터를 보여 주고 쓰는 중이거나 확인할 수 없는 것은 지우지 않습니다. 기능마다 자세한 설명은 [기능 안내](docs/features.md)에 있습니다.

## 화면

왼쪽은 디스크 화면이고 오른쪽은 메뉴 막대 패널입니다. 디스크 화면의 정리 목록과 공간 지도는 예시 데이터입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/disk-dark.png">
    <img src="docs/screenshots/disk-light.png" alt="디스크 화면. 용량 막대, 기기 AI 탐색 진행, 폴더 크기대로 칸을 나눈 공간 지도와 지울 것이 많은 곳, 지워도 되는 것 목록" width="520">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menubar-dark.png">
    <img src="docs/screenshots/menubar-light.png" alt="메뉴 막대 패널. 세 겹 활동 링과 CPU·GPU·메모리 숫자, 메모리, 디스크, Claude 5시간·주간과 GPT 한도 사용량 막대, 즉시 정리의 바로 지우기 단추, 다음 정기 정리 시각과 Macbak 열기·설정·종료" width="270">
  </picture>
</p>

메뉴 막대 아이콘에 마우스를 올리면 아이콘마다 이름과 뜻을 보여 줍니다. 올린 아이콘은 지금 상태도 한 문장으로 알려 줍니다. 그림은 네 항목을 모두 켠 모습이고 수치는 예시 데이터입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menubar-hint-dark.png">
    <img src="docs/screenshots/menubar-hint-light.png" alt="메뉴 막대 설명 카드. CPU·메모리·디스크·Claude 아이콘에서 내려온 선이 이름과 뜻으로 이어지고 아래에 '995 GB 중 528 GB 남음'이라고 적힌 모습" width="400">
  </picture>
</p>

메모리 지도는 실행 중인 프로그램마다 쓰는 메모리만큼 칸을 그립니다. 브라우저 칸을 누르면 페이지 프로세스가 시작한 순서대로 번호를 달고 나뉩니다. 고른 페이지만 끊거나 '열린 탭 보기'로 탭을 골라 닫습니다. 그림의 프로그램은 예시 데이터입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/memory-map-dark.png">
    <img src="docs/screenshots/memory-map-light.png" alt="메모리 지도. Safari, Xcode, iPhone 시뮬레이터, Slack 같은 프로그램이 쓰는 메모리만큼 칸을 나눈 지도와 가장 많이 쓰는 프로그램" width="800">
  </picture>
</p>
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/memory-map-browser-dark.png">
    <img src="docs/screenshots/memory-map-browser-light.png" alt="메모리 지도에서 Safari 칸을 연 모습. 페이지 1부터 12까지 크기대로 나뉜 칸과 열린 탭 보기 단추" width="800">
  </picture>
</p>

AI 활동 화면은 도구별 CPU 사용량과 세션, 켠 계정의 사용량을 보여 줍니다. 그림의 사용량은 예시 데이터입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ai-activity-dark.png">
    <img src="docs/screenshots/ai-activity-light.png" alt="AI 활동 화면. 제조사별 CPU 그래프와 5시간·주간 사용량을 담은 도구 카드" width="800">
  </picture>
</p>

AI 업데이트 화면은 Claude Code와 GPT CLI의 새 버전에서 바뀐 핵심을 버전마다 카드 한 장으로 보여 줍니다. 요약을 켜면 이 Mac에 로그인된 Claude Code가 한국어로 씁니다. 그림의 버전과 요약은 예시 데이터입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ai-updates-dark.png">
    <img src="docs/screenshots/ai-updates-light.png" alt="AI 업데이트 화면. 왼쪽에 GPT CLI 버전 목록, 오른쪽에 고른 버전에서 가장 크게 바뀐 것 하나와 다음으로 바뀐 것 둘을 적은 카드" width="800">
  </picture>
</p>

왼쪽은 업데이트 소식 시트로 0.11.0 노트를 보여 줍니다. 오른쪽은 문제 보고 창이고 계정과 첨부는 예시 데이터입니다.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/news-sheet-dark.png">
    <img src="docs/screenshots/news-sheet-light.png" alt="업데이트 소식 시트. 왼쪽에 업데이트 소식, 문제 보고, 설정 두 칸, 고친 것, 그 밖에 목록과 오른쪽에 고른 항목의 설명과 설정에서 보기 단추" width="480">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/issue-sheet-dark.png">
    <img src="docs/screenshots/issue-sheet-light.png" alt="문제 보고 창. 버그와 제안, 제목과 내용, 사진 한 장과 동영상 한 개 첨부, 앱·시스템 정보 붙이기, 올리기 단추" width="322">
  </picture>
</p>

## 설치

Apple silicon Mac과 macOS 14 이상이 필요합니다. Liquid Glass 디자인은 macOS 26 이상에서 보입니다. 기기 AI는 macOS 26 이상에서 Apple Intelligence를 쓸 수 있을 때만 동작합니다.

### 터미널에서 git으로 설치

Xcode 26 이상이 있어야 합니다. 앱 아이콘과 Liquid Glass 화면을 빌드하는 데 씁니다. 저장소를 받아 그 자리에서 빌드하고 Applications 폴더에 넣습니다.

```bash
git clone https://github.com/jaewooongyun/macbak.git ~/macbak
cd ~/macbak
bash scripts/build-app.sh                # dist/Macbak.app 빌드 (처음에는 몇 분 걸립니다)
rm -rf /Applications/Macbak.app
ditto dist/Macbak.app /Applications/Macbak.app
open /Applications/Macbak.app
```

새 버전은 받아 둔 폴더에서 다시 빌드해 바꿉니다.

```bash
cd ~/macbak
git pull
bash scripts/build-app.sh
pgrep -x Macbak >/dev/null && osascript -e 'tell application id "local.roomloop.native" to quit'
rm -rf /Applications/Macbak.app
ditto dist/Macbak.app /Applications/Macbak.app
open /Applications/Macbak.app
```

- 이렇게 빌드한 앱은 배포용 인증서가 아닌 임시 서명(ad-hoc)으로 서명되어 앱 안에서 업데이트를 확인하지 않습니다.
- 이 Mac에서 만든 앱이라 처음 열 때 "그래도 열기"를 누를 필요가 없습니다.
- 다시 빌드하면 서명이 바뀌어 macOS가 Finder나 브라우저 제어 같은 권한을 다시 물을 수 있습니다.
- DMG 파일이 필요하면 빌드한 뒤 `bash scripts/make-dmg.sh`로 `dist/Macbak-<버전>.dmg`를 만듭니다.

### DMG로 설치

1. [Releases](../../releases/latest)에서 `Macbak-<버전>.dmg`를 받습니다.
2. DMG를 열어 Macbak을 Applications 폴더로 끌어 놓습니다.
3. 공증하지 않은 앱이라 처음 열 때 macOS가 막습니다. 시스템 설정의 개인정보 보호 및 보안에서 "그래도 열기"를 누릅니다.

DMG로 설치한 앱은 그다음 업데이트를 앱 안에서 받습니다. 0.1.0은 업데이트 기능이 없어서 새 버전을 한 번 직접 받아야 합니다.

## 개인정보

검사와 기기 AI 판단은 모두 이 Mac 안에서 합니다. 검사 결과나 파일 정보는 밖으로 보내지 않습니다.

- AI 대화 기록은 파일 이름과 수정 시각만 보고 기기 AI는 이름과 크기, 날짜만 봅니다. 둘 다 파일 내용은 열지 않습니다.
- 프로세스는 이름과 실행 경로를 읽고 비밀값이 있을 수 있는 인자는 읽지 않습니다.
- 인터넷 연결은 업데이트와 문제 보고, 켜 둔 AI 사용량 확인, AI 업데이트 때뿐입니다. AI 업데이트는 그 화면을 한 번 연 뒤부터 새 버전을 확인합니다. AI 사용량과 AI 업데이트의 요약은 기본으로 꺼져 있습니다.
- 브라우저 탭 목록과 화면 기록은 그 기능을 쓸 때만 권한을 묻습니다. 탭 제목과 주소는 저장하지 않고 기록은 Macbak 창만 담습니다.
- 앱은 실행 보호(hardened runtime)로 서명해 다른 프로그램이 앱에 끼어들어 Macbak이 받은 권한을 쓰지 못합니다.

무엇을 읽고 어디에 연결하는지는 [개인정보와 보안](docs/privacy.md)에 자세히 있습니다.

## 문서

자세한 동작과 판정 규칙은 `docs/`에 있습니다.

- [기능 안내](docs/features.md)
- [개인정보와 보안](docs/privacy.md)
- [화면과 활동 링](docs/screens.md)
- [정리](docs/cleanup.md)
- [메뉴 막대](docs/menubar.md)
- [AI 도구 추가하기](docs/ai-tools.md)
- [개발 기록](docs/development.md)
- 조직에서 따로 빌드해 배포한다면: [판 설정](docs/development.md#판-설정)

테스트는 `swift test`로 돌립니다.
