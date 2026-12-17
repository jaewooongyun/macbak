<img src="docs/icon.png" alt="Macbak 앱 아이콘. 사용량만큼 칠한 링을 수영 튜브처럼 낀 찹쌀떡 캐릭터" width="128">

# Macbak

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/glance-dark.png">
  <img src="docs/screenshots/glance-light.png" alt="한눈에 화면. CPU·GPU·메모리 압력 활동 링, 메모리·디스크 카드, Claude·GPT 사용량 카드와 AI 카드" width="880">
</picture>

내 Mac의 상태를 한눈에 보는 macOS 앱입니다. 디스크와 메모리, AI 도구 사용량을 실시간으로 보여 주고 쌓인 캐시 가운데 지워도 되는 것만 골라 정리합니다. 이름은 한국어 "맥박"을 영문으로 적은 것입니다.

## 할 수 있는 일

- 한눈에 맨 위에서 CPU, GPU, 메모리 압력을 링과 숫자로 봅니다. CPU는 모든 코어를 합친 비율이고, AI 도구마다의 CPU는 "코어 1.5개"처럼 코어 몇 개를 쓰는지로 적습니다.
- 메모리 화면은 메모리가 늘 꽉 차 보이는 까닭을 압축 전 크기와 스왑으로 풀어 한 문장으로 알려 주고, 어떤 프로그램이 메모리를 많이 쓰는지 메모리 지도로 보여 줍니다. Safari나 Chromium 계열 브라우저 칸을 누르면 페이지 프로세스가 크기대로 나뉘어, 큰 페이지 하나만 끊거나 열린 탭을 골라 닫을 수 있습니다. 브라우저는 켜 둔 채입니다.
- 디스크 정리는 Xcode와 앱 캐시, 로그, 시뮬레이터, 프로젝트의 빌드 산출물과 `node_modules`, AI 도구 캐시를 검사해 "지워도 되는 것", "골라서 지울 것", "지우면 안 되는 것"으로 나눕니다.
- 공간 지도는 디스크가 어디에 쓰였는지 폴더 크기대로 칸을 나눠 그립니다. 칸을 누르면 그 폴더 안으로 들어가고, 옆 패널에서 그 폴더의 정리 후보를 고르면 아래 정리 목록에도 체크됩니다. 지우는 것은 언제나 '정리…' 확인 창을 거칩니다.
- 작업 폴더에 남은 시뮬레이터용 앱 빌드와 오래된 화면 캡처·녹화 폴더(기본 14일)도 찾습니다. 경로를 누르면 Finder에서 열어 확인할 수 있고, 직접 골라야 지웁니다.
- 늘 켜 둔 앱이 붙잡고 있는 캐시는 그 앱을 끄고 다시 검사한 뒤 통째로 고를 수 있습니다.
- 메모리 정리는 아무도 쓰지 않는 시뮬레이터를 끕니다. 안 쓰는 앱이나 주인 없는 개발 도구, 오래 쉬는 AI 세션은 골라서 끝냅니다.
- iOS 말고도 Android, 웹·서버, Python, Rust, 컨테이너, 로컬 AI 같은 작업 환경을 알아보고 해당하는 항목만 보여 줍니다.
- 규칙으로 판단하지 못한 폴더는 기기 AI(macOS 26 이상)에게 물어볼 수 있습니다. 정리 대상이 되려면 사람이 승인해야 합니다.
- AI 활동 화면에서 Claude Code, GPT CLI, Gemini CLI 같은 도구의 세션과 CPU, 메모리, 저장 공간을 제조사별로 볼 수 있습니다.
- AI 저장 공간 화면은 끝난 백그라운드 작업의 임시 파일을 작업마다 한 줄씩 보여 주고, 직접 골라야 지웁니다.
- 설정에서 켜면 Claude와 GPT의 AI 사용량(5시간·주간 한도를 쓴 비율)을 메뉴 막대, 패널, 한눈에, AI 활동에 보여 줍니다.
- 메뉴 막대에서 상태를 보고 다시 생기는 캐시를 버튼 하나로 지웁니다. 정기 정리를 켜면 정해진 시각마다 이 캐시를 지웁니다.
- 메뉴 막대 항목이 보이는 동안 Dock의 '종료'나 ⌘Q는 창만 닫고 Macbak은 메뉴 막대에서 계속 돕니다. 완전히 끝내려면 패널의 '종료'를 누릅니다.
- 업데이트한 뒤 처음 열면 사이드바 아래 카드에 이번 버전에서 바뀐 것을 보여 줍니다. '자세히'를 누르면 기능마다 설명을 보고 그 화면으로 바로 갑니다. 건너뛴 버전에서 바뀐 것도 한 줄씩 함께 나옵니다.
- 사이드바 아래 '문제 보고'에서 문제나 제안을 GitHub 이슈로 올립니다. Macbak 창을 사진이나 동영상으로 찍어 붙일 수 있고, 찍는 동안 막대가 저장했는지와 기록 중인지를 보여 줍니다. 이 Mac의 GitHub CLI(gh) 계정으로 올리고, 로그인하지 않았으면 앱에서 일회용 코드로 로그인합니다. gh가 없으면 브라우저의 새 이슈 창에 글을 채웁니다.

정리는 휴지통을 거치지 않아 되돌릴 수 없습니다. 그래서 지우기 전에 함께 사라지는 데이터를 보여 주고 쓰는 중이거나 확인할 수 없는 것은 지우지 않습니다. 정리하는 동안 다른 화면으로 가도 진행 패널과 '중단' 버튼은 그대로 남습니다. 검사한 지 10분이 지나 거절된 항목은 그 자리에서 다시 검사하고, 판정이 그대로일 때만 한 번 더 지웁니다.

## 화면

왼쪽은 디스크 화면(정리 목록과 공간 지도는 예시 데이터), 오른쪽은 메뉴 막대 패널입니다.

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

메모리 지도는 실행 중인 프로그램마다 쓰는 메모리만큼 칸을 그립니다. 브라우저 칸을 누르면 페이지 프로세스가 시작한 순서대로 번호가 붙어 나뉘고, 고른 페이지만 끊거나 '열린 탭 보기'로 탭을 골라 닫습니다. 그림의 프로그램은 예시 데이터입니다.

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

- 이렇게 빌드한 앱은 배포용 인증서가 아닌 임시 서명(ad-hoc)으로 서명되어 앱 안에서 업데이트를 확인하지 않습니다. 새 버전은 위처럼 `git pull` 뒤 다시 빌드합니다.
- 이 Mac에서 만든 앱이라 처음 열 때 "그래도 열기"를 누를 필요가 없습니다.
- 다시 빌드하면 서명이 바뀌어, macOS가 Finder나 브라우저 제어 같은 권한을 다시 물을 수 있습니다.
- DMG 파일이 필요하면 빌드한 뒤 `bash scripts/make-dmg.sh`로 `dist/Macbak-<버전>.dmg`를 만듭니다.

### DMG로 설치

1. [Releases](../../releases/latest)에서 `Macbak-<버전>.dmg`를 받습니다.
2. DMG를 열어 Macbak을 Applications 폴더로 끌어 놓습니다.
3. 공증하지 않은 앱이라 처음 열 때 macOS가 막습니다. 시스템 설정의 개인정보 보호 및 보안에서 "그래도 열기"를 누릅니다.

DMG로 설치한 앱은 그다음 업데이트를 앱 안에서 받습니다. 0.1.0은 업데이트 기능이 없어서 새 버전을 한 번 직접 받아야 합니다.

## 개인정보

검사와 기기 AI 판단은 모두 이 Mac 안에서 합니다. 검사 결과나 파일 정보는 밖으로 보내지 않습니다.

- 프로세스는 이름, 실행 경로, `argv[0]`만 읽습니다. node 같은 런타임은 스크립트 경로 하나를 더 읽고 비밀값이 있을 수 있는 나머지 인자는 읽지 않습니다.
- 브라우저의 탭 제목과 주소는 메모리 지도에서 '열린 탭 보기'를 누를 때만 그 브라우저에 묻습니다. 화면에만 보여 주고 어디에도 저장하지 않습니다. 처음 한 번 macOS가 Macbak이 그 브라우저를 제어해도 되는지 묻습니다.
- AI 대화 기록은 파일 이름과 수정 시각만 보고 내용은 열지 않습니다. Claude Code 세션 파일은 상태를 적은 칸만 읽습니다.
- 기기 AI는 항목의 이름, 크기, 날짜만 보고 파일 내용은 읽지 않습니다.
- 인터넷 연결은 세 경우뿐입니다. 업데이트를 확인하고 받을 때 GitHub에 접속합니다. 문제 보고 창을 열면 이 Mac의 gh가 GitHub에 로그인한 계정을 묻습니다. 로그인과 이슈 올리기, 브라우저로 이어 쓰기도 GitHub에 접속합니다. gh의 사용 통계 전송은 끄고 부릅니다. AI 사용량을 켠 계정은 그 도구의 프로그램(Claude Code · GPT CLI)이 자기 회사 서버에 남은 한도를 묻습니다. AI 사용량은 계정마다 기본으로 꺼져 있습니다.
- 문제 보고의 동영상 기록에만 화면 기록 권한을 씁니다. 기록할 때 처음 한 번 묻습니다. 사진은 권한 없이 Macbak 창을 직접 그려 찍고 권한을 이미 줬으면 팝오버까지 담습니다. 사진과 기록 모두 Macbak 창만 담고 다른 앱 창은 담지 않습니다.
- AI 사용량을 읽을 때 Macbak은 로그인 정보와 대화 내용을 읽지 않습니다. 프로그램이 이미 로그인한 정보를 그대로 쓰고, 묻는 동안 대화 기록은 남지 않습니다.

## 문서

자세한 동작과 판정 규칙은 `docs/`에 있습니다.

- [화면과 활동 링](docs/screens.md)
- [정리](docs/cleanup.md)
- [메뉴 막대](docs/menubar.md)
- [AI 도구 추가하기](docs/ai-tools.md)
- [개발 기록](docs/development.md)

테스트는 `swift test`로 돌립니다.
