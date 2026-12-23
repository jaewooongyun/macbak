#!/bin/bash
# Installs an organization's build of Macbak (scripts/edition.sh) from the GitHub releases of its private repository, and
# replaces an installed one with a newer release. GitHub's own CLI does the downloading with the person's login; this
# script never reads a token.
#
#   install.sh <owner/name> <tag>                     first install, into /Applications
#   install.sh --prepare <owner/name> <tag> <app>     downloads and checks an update of <app>. Exits 0 with ready:<path> as
#                                                     the last line, or 1 with the reason there
#   install.sh --swap <new app> <app> <pid>           waits for <pid> to end, puts the new app in place and opens it. When it
#                                                     cannot, the old app opens again with --update-problem <reason>
#
# The first install starts from this file alone, at the tag it installs:
#   tag="$(gh api repos/<owner/name>/releases/latest --jq .tag_name)" &&
#   gh api -H "Accept: application/vnd.github.raw" "repos/<owner/name>/contents/tools/install.sh?ref=$tag" | bash -s -- <owner/name> "$tag"
#
# The app runs the copy in its own bundle, with MACBAK_GH set to the gh it found. MACBAK_INSTALL_DIR, MACBAK_OPEN and
# MACBAK_SWAP_WAIT stand in for /Applications, open and the 60 seconds in scripts/check-install.sh.

# Everything is a function and the last line starts it, so a download cut short runs nothing.

say() { printf '%s\n' "$*"; }
fail() { say "$*"; exit 1; }

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null; }

repository_ok() {
    local LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9-]+/([A-Za-z0-9._-]+)$ ]] && [ "${BASH_REMATCH[1]}" != . ] && [ "${BASH_REMATCH[1]}" != .. ]
}
tag_ok() { local LC_ALL=C; [[ "$1" =~ ^v[0-9]+(\.[0-9]+)*$ ]]; }

# --- gh ---------------------------------------------------------------------------------------------------------------

# The variables are those the app removes and adds (GitHubCLI in Sources/Macbak/App/IssueReport.swift): a token in the
# environment, or another host, would answer in place of the person's login.
GH_ENV=(env -u GH_HOST -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN -u GH_DEBUG -u GH_FORCE_TTY
        GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_TELEMETRY=0 GH_BROWSER=/usr/bin/true)
run_gh() { "${GH_ENV[@]}" "$GH" "$@" </dev/null; }

find_gh() {
    local candidate
    GH="${MACBAK_GH:-}"
    if [ -z "$GH" ] && [ "$1" = search ]; then
        for candidate in "$(PATH="$CALLER_PATH" command -v gh)" /opt/homebrew/bin/gh /usr/local/bin/gh; do
            [ -n "$candidate" ] && [ -x "$candidate" ] && { GH="$candidate"; break; }
        done
    fi
    [ -n "$GH" ] && [ -x "$GH" ] || fail "GitHub CLI(gh)를 찾지 못했습니다. brew install gh로 설치한 뒤 gh auth login을 실행하십시오."
}

# $1 gh's exit code · $2 what was being read
gh_failed() {
    [ "$1" -ne 4 ] || fail "GitHub에 로그인되어 있지 않습니다. 터미널에서 gh auth login을 실행하십시오."
    fail "$2 받지 못했습니다. 저장소를 볼 권한과 네트워크 연결을 확인하십시오."
}

# --- What to install --------------------------------------------------------------------------------------------------

# Four values from edition/internal.env at the tag; the rest of the file is the build's business. Nothing in it runs.
read_edition() {
    local repository="$1" tag="$2" text key value status LC_ALL=C
    text="$(run_gh api --hostname github.com -H "Accept: application/vnd.github.raw" "repos/$repository/contents/edition/internal.env?ref=$tag" 2>/dev/null)"
    status=$?
    [ "$status" -eq 0 ] || gh_failed "$status" "${tag}의 판 설정을"
    for key in BUNDLE_ID APP_NAME REPOSITORY CERT; do
        value="$(sed -n "s/^$key=//p" <<<"$text")"
        case "$key" in
            BUNDLE_ID) [[ "$value" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] ;;
            APP_NAME) [[ "$value" =~ ^[A-Za-z0-9]([A-Za-z0-9\ -]*[A-Za-z0-9])?$ ]] ;;
            REPOSITORY) [ "$value" = "$repository" ] ;;
            CERT) [[ "$value" =~ ^[0-9A-Fa-f]{40}$ ]] ;;
        esac || fail "${tag}의 판 설정에서 $key 값이 없거나 맞지 않습니다."
        printf -v "$key" '%s' "$value"
    done
    REQUIREMENT="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$(tr 'A-F' 'a-f' <<<"$CERT")\""
}

# The requirement an installed app was signed to meet names its identifier and certificate; an update must meet it too.
# Any other form (an ad-hoc signature names only its own hash) cannot tell who built the update.
requirement_of() {
    local LC_ALL=C pattern='^designated => (identifier "([A-Za-z0-9.-]+)" and certificate leaf = H"[0-9a-f]{40}")$'
    [[ "$(codesign -d -r- "$1" 2>/dev/null)" =~ $pattern ]] || return 1
    REQUIREMENT="${BASH_REMATCH[1]}"
    BUNDLE_ID="${BASH_REMATCH[2]}"
}

# --- Download and check ----------------------------------------------------------------------------------------------

FOLDER=""      # this run's own temporary folder
KEEP=""        # set once the app in it is handed over
GH_PID=""      # the download under way
drop_download() {
    [ -n "$FOLDER" ] || return 0
    [ ! -d "$FOLDER/mnt" ] || hdiutil detach "$FOLDER/mnt" >/dev/null 2>&1 || hdiutil detach -force "$FOLDER/mnt" >/dev/null 2>&1
    [ -n "$KEEP" ] || rm -rf "$FOLDER"
}

# $1 repository · $2 tag · $3 the installed app, or a path with nothing there. Sets NEW to the checked app.
download() {
    local repository="$1" tag="$2" installed="$3" name="Macbak-${2#v}.dmg" status expected actual apps
    # Readable by this person only, so nobody else can change the app between the check and the install.
    FOLDER="$(mktemp -d "${TMPDIR:-/tmp}/macbak-update.XXXXXX")" || fail "임시 폴더를 만들지 못했습니다."
    trap drop_download EXIT
    # bash acts on a signal only after the command it runs ends, but at once while it waits for one in the background. So
    # when the app gives up on a slow download, gh ends too and the folder goes.
    trap '[ -z "$GH_PID" ] || { kill "$GH_PID"; wait "$GH_PID"; } 2>/dev/null; exit 1' HUP INT TERM
    "${GH_ENV[@]}" "$GH" release download "$tag" -R "github.com/$repository" -p "$name" -p "$name.sha256" -D "$FOLDER" </dev/null >/dev/null 2>&1 &
    GH_PID=$!
    wait "$GH_PID"
    status=$?
    GH_PID=""
    [ "$status" -eq 0 ] || gh_failed "$status" "${tag}를"
    [ -f "$FOLDER/$name" ] || fail "${tag}에 $name 파일이 없습니다."
    [ -f "$FOLDER/$name.sha256" ] || fail "${tag}에 체크섬 파일이 없어 받은 파일을 확인할 수 없습니다."
    # Only the value: the file name beside it is not used to find anything.
    expected="$(awk 'NR == 1 { print tolower($1) }' "$FOLDER/$name.sha256")"
    actual="$(shasum -a 256 <"$FOLDER/$name" | awk '{ print $1 }')"
    [ "${#actual}" -eq 64 ] && [ "$expected" = "$actual" ] || fail "받은 파일이 체크섬과 다릅니다."
    hdiutil verify "$FOLDER/$name" >/dev/null 2>&1 || fail "받은 디스크 이미지가 손상되었습니다."
    mkdir "$FOLDER/mnt" \
        && hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$FOLDER/mnt" "$FOLDER/$name" >/dev/null 2>&1 \
        || fail "받은 디스크 이미지를 열지 못했습니다."
    apps=("$FOLDER/mnt"/*.app)
    [ "${#apps[@]}" -eq 1 ] && [ -d "${apps[0]}" ] && [ ! -L "${apps[0]}" ] || fail "디스크 이미지에 앱이 하나만 있어야 합니다."
    NEW="$FOLDER/$(basename "${apps[0]}")"
    ditto "${apps[0]}" "$NEW" || fail "받은 앱을 복사하지 못했습니다."
    hdiutil detach "$FOLDER/mnt" >/dev/null 2>&1 || hdiutil detach -force "$FOLDER/mnt" >/dev/null 2>&1
    rmdir "$FOLDER/mnt" 2>/dev/null
    rm -f "$FOLDER/$name" "$FOLDER/$name.sha256"
    check_new "$NEW" "$installed" || fail "$REASON"
    [ "$(plist "$NEW" CFBundleShortVersionString)" = "${tag#v}" ] || fail "받은 앱의 버전이 ${tag}와 다릅니다."
}

# Whether the app at $1 may take the place of $2: signed as REQUIREMENT asks, the same app, and a newer build when one is
# installed. Sets REASON when not. Asked after the download and again right before the swap.
check_new() {
    local LC_ALL=C new_build old_build
    codesign --verify --deep --strict -R="$REQUIREMENT" "$1" >/dev/null 2>&1 \
        || { REASON="받은 앱의 서명이 이 앱의 인증서와 다릅니다."; return 1; }
    # The signature's identifier and Info.plist's are written apart; macOS goes by the second for settings.
    [ "$(plist "$1" CFBundleIdentifier)" = "$BUNDLE_ID" ] || { REASON="받은 앱의 번들 ID가 다릅니다."; return 1; }
    new_build="$(plist "$1" CFBundleVersion)"
    [[ "$new_build" =~ ^[0-9]+$ ]] || { REASON="받은 앱의 빌드 번호를 읽지 못했습니다."; return 1; }
    [ -e "$2" ] || return 0
    old_build="$(plist "$2" CFBundleVersion)"
    [[ "$old_build" =~ ^[0-9]+$ ]] || { REASON="설치된 앱의 빌드 번호를 읽지 못했습니다."; return 1; }
    [ "$new_build" -gt "$old_build" ] || { REASON="설치된 앱이 같은 버전이거나 더 새롭습니다(빌드 $old_build)."; return 1; }
}

# --- The place it goes ------------------------------------------------------------------------------------------------

# Whether what is at $1 may be replaced: not running, and the same app. Sets REASON when not.
check_place() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    [ -d "$1" ] && [ ! -L "$1" ] || { REASON="$1 자리에 앱이 아닌 것이 있습니다."; return 1; }
    [ "$(plist "$1" CFBundleIdentifier)" = "$BUNDLE_ID" ] || { REASON="$1 자리에 다른 곳에서 받은 앱이 있습니다. 그 앱을 종료하고 지운 뒤 다시 실행하십시오."; return 1; }
    ! is_running "$1" || { REASON="$(basename "$1" .app)이 실행 중입니다. 종료한 뒤 다시 실행하십시오."; return 1; }
}

# Whole paths compared as text: a name may hold characters a pattern would read otherwise. The list is read to its end
# first: `ps | grep -q` ends ps early, and pipefail then turns a found app into "not running".
is_running() { grep -qxF -e "$1/Contents/MacOS/Macbak" <<<"$(ps -axww -o comm=)"; }

open_app() { "${MACBAK_OPEN:-/usr/bin/open}" "$@" >/dev/null 2>&1; }

LOCK=""        # held by this run
OLD=""         # the old app's hidden name while the swap is under way
EMPTY=""       # set while a first install is under way: nothing was there before
STAGED=""
TARGET=""
# Puts the old app back, or nothing, when the swap did not finish, and lets go of the lock. Also runs when a signal ends the script.
settle() {
    if [ -n "$OLD" ] && [ -e "$OLD" ]; then
        rm -rf "$TARGET"
        mv "$OLD" "$TARGET"
    fi
    [ -z "$EMPTY" ] || rm -rf "$TARGET"
    [ -z "$STAGED" ] || rm -rf "$STAGED"
    [ -z "$LOCK" ] || rm -f "$LOCK"
    LOCK="" OLD="" STAGED="" EMPTY=""
}

# $1 the checked new app · $2 the place, whose folder exists. REQUIREMENT and BUNDLE_ID are set, or read from the installed
# app when $3 is "installed". Sets REASON when it fails; the old app is then back in place.
put_in_place() {
    local new="$1" folder name hidden
    folder="$(cd "$(dirname "$2")" 2>/dev/null && pwd -P)" || { REASON="$(dirname "$2") 폴더가 없습니다."; return 1; }
    name="$(basename "$2")"
    TARGET="$folder/$name"
    hidden="$folder/.$name"
    [ -w "$folder" ] || { REASON="$folder 폴더에 쓸 수 없습니다. 이 폴더를 바꿀 수 있는 계정에서 설치하십시오."; return 1; }
    # One installer at a time for each place. shlock takes over a lock whose process is gone.
    /usr/bin/shlock -f "$hidden.lock" -p $$ || { REASON=busy; return 1; }
    LOCK="$hidden.lock"
    trap 'settle; drop_download' EXIT
    trap 'exit 1' HUP INT TERM
    # Left by a run that was cut off (a power loss): the old app is the good one unless a new one already took its place.
    if [ -e "$hidden.old" ]; then
        if [ -e "$TARGET" ]; then rm -rf "$hidden.old"; else mv "$hidden.old" "$TARGET"; fi
    fi
    rm -rf "$hidden.new"
    if [ "${3:-}" = installed ]; then
        requirement_of "$TARGET" || { REASON="설치된 앱의 서명을 확인하지 못했습니다."; settle; return 1; }
    fi
    STAGED="$hidden.new"
    ditto "$new" "$STAGED" || { REASON="새 앱을 $folder 폴더에 복사하지 못했습니다."; settle; return 1; }
    # Minutes may have passed since the download: the place, the build and the signature are asked again, of the copy
    # that goes in.
    check_place "$TARGET" && check_new "$STAGED" "$TARGET" || { settle; return 1; }
    OLD="$hidden.old"
    if [ -e "$TARGET" ] && ! mv "$TARGET" "$OLD"; then
        REASON="설치된 앱을 옮기지 못했습니다. 시스템 설정의 개인정보 보호 및 보안 → 앱 관리에서 이 앱을 허용했는지 확인하십시오."
        settle
        return 1
    fi
    [ -e "$OLD" ] || EMPTY=yes
    mv "$STAGED" "$TARGET" || { REASON="새 앱을 제자리에 두지 못했습니다."; settle; return 1; }
    # An app that runs by now was opened, whatever `open` says.
    open_app "$TARGET" || is_running "$TARGET" || { REASON="새 앱을 열지 못했습니다."; settle; return 1; }
    # The new app stays from here on: a signal during the removal must not bring back half an app.
    hidden="$OLD"
    OLD="" EMPTY=""
    rm -rf "$hidden"
    settle
}

# --- The three uses ---------------------------------------------------------------------------------------------------

first_install() {
    local repository="$1" tag="$2" target
    repository_ok "$repository" && tag_ok "$tag" || fail "쓰는 법: install.sh <소유자/저장소> <태그>"
    find_gh search
    read_edition "$repository" "$tag"
    target="${MACBAK_INSTALL_DIR:-/Applications}/$APP_NAME.app"
    check_place "$target" || fail "$REASON"
    say "$APP_NAME ${tag#v}을 받고 있습니다."
    download "$repository" "$tag" "$target"
    if ! put_in_place "$NEW" "$target"; then
        [ "$REASON" != busy ] || REASON="다른 설치가 진행 중입니다. 끝난 뒤 다시 실행하십시오."
        fail "$REASON"
    fi
    say "$APP_NAME ${tag#v}을 $TARGET 에 설치했습니다."
}

prepare() {
    repository_ok "$1" && tag_ok "$2" || fail "저장소나 태그의 꼴이 맞지 않습니다."
    find_gh given
    requirement_of "$3" || fail "설치된 앱의 서명을 확인하지 못해 업데이트하지 않습니다."
    download "$1" "$2" "$3"
    KEEP=yes
    say "ready:$NEW"
}

swap() {
    local new="$1" installed="$2" pid="$3" deadline
    # The app that started this has quit, and with it the reader of this script's output.
    trap '' PIPE
    # The download goes away however this ends; only a folder `download` made, as the path came in as an argument.
    case "$(basename "$(dirname "$new")")" in macbak-update.*) FOLDER="$(dirname "$new")" ;; esac
    trap drop_download EXIT
    [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" -gt 1 ] || fail "프로세스 번호가 맞지 않습니다."
    deadline=$((SECONDS + ${MACBAK_SWAP_WAIT:-60}))
    while kill -0 "$pid" 2>/dev/null; do
        [ "$SECONDS" -lt "$deadline" ] || fail "앱이 종료되지 않아 업데이트하지 않았습니다."
        sleep 0.2
    done
    put_in_place "$new" "$installed" installed && return
    # The run that holds the lock opens the app when it is through.
    [ "$REASON" != busy ] || fail "다른 설치가 진행 중입니다."
    open_app "$installed" --args --update-problem "$REASON"
    fail "$REASON"
}

main() {
    set -uo pipefail
    # What checks and moves the app is macOS's own, whatever else is on the caller's PATH; only gh may come from there.
    CALLER_PATH="$PATH"
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    case "${1:-}" in
        --prepare) [ $# -eq 4 ] || fail "쓰는 법: install.sh --prepare <소유자/저장소> <태그> <설치된 앱>"; prepare "$2" "$3" "$4" ;;
        --swap) [ $# -eq 4 ] || fail "쓰는 법: install.sh --swap <받은 앱> <설치된 앱> <pid>"; swap "$2" "$3" "$4" ;;
        *) [ $# -eq 2 ] || fail "쓰는 법: install.sh <소유자/저장소> <태그>"; first_install "$1" "$2" ;;
    esac
}

main "$@"
exit
