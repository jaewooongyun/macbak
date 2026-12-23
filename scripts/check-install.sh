#!/bin/bash
# Runs tools/install.sh for real against an edition's DMG, with a stand-in for gh and for `open` and a temporary folder in
# place of /Applications: every case prints PASS <name>, or FAIL <name> with what went wrong, and any FAIL ends in exit 1.
# No app is opened and nothing outside the temporary folder is touched. release.sh runs it before an edition's release.
#
#   scripts/check-install.sh <folder with one Macbak-<version>.dmg>
#
# It needs the edition's signing certificate: the older, newer and wrong apps it tries are small stand-ins signed here.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL="$ROOT/tools/install.sh"
die() { echo "check-install: $*" >&2; exit 1; }

DMGS=("${1:?usage: scripts/check-install.sh <folder with the DMG>}"/Macbak-*.dmg)
[ "${#DMGS[@]}" -eq 1 ] && [ -f "${DMGS[0]}" ] || die "the folder must hold exactly one Macbak-<version>.dmg"
DMG="${DMGS[0]}"

T="$(cd "$(mktemp -d)" && pwd -P)"
trap 'hdiutil detach "$T/mnt" >/dev/null 2>&1; chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir "$T/mnt" "$T/bin"

pb() { /usr/libexec/PlistBuddy -c "$2" "$1/Contents/Info.plist"; }
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$T/mnt" "$DMG" >/dev/null || die "cannot open $DMG"
REAL=("$T/mnt"/*.app)
APP_NAME="$(basename "${REAL[0]}" .app)"
BUNDLE_ID="$(pb "${REAL[0]}" "Print :CFBundleIdentifier")"
VERSION="$(pb "${REAL[0]}" "Print :CFBundleShortVersionString")"
BUILD="$(pb "${REAL[0]}" "Print :CFBundleVersion")"
REPOSITORY="$(pb "${REAL[0]}" "Print :MacbakRepository")"
CERT="$(codesign -d -r- "${REAL[0]}" 2>/dev/null | sed -n 's/^designated => .*certificate leaf = H"\([0-9a-f]*\)"$/\1/p' | tr 'a-f' 'A-F')"
hdiutil detach "$T/mnt" >/dev/null
[ -n "$CERT" ] || die "the app in $DMG is not signed with a certificate"

# --- Stand-ins --------------------------------------------------------------------------------------------------------

# Answers from the folder $SERVE and writes down how it was called. $GH_EXIT ends every call with that code.
cat > "$T/bin/fake-gh" <<'GH'
#!/bin/bash
{ echo "CALL $0 $*"; env | grep -E '^(GH_|GITHUB_)' | sort; } >> "$GH_LOG"
[ -z "${GH_EXIT:-}" ] || exit "$GH_EXIT"
if [ "$1" = api ]; then
    case "$*" in *"/contents/edition/internal.env?ref=v"*) cat "$SERVE/internal.env"; exit ;; *) exit 1 ;; esac
fi
# release download <tag> -R <repository> -p <name> -p <name> -D <folder>: what exists is copied, as gh does.
into="" names=() found=""
while [ $# -gt 0 ]; do
    case "$1" in -D) into="$2"; shift ;; -p) names+=("$2"); shift ;; esac
    shift
done
for name in "${names[@]}"; do [ -f "$SERVE/$name" ] && cp "$SERVE/$name" "$into/" && found=yes; done
[ -n "$found" ]
GH
printf '#!/bin/bash\nprintf "%%s\\n" "$@" >> "$OPEN_LOG"\nsleep "${OPEN_TAKES:-0}"\nexit "${OPEN_EXIT:-0}"\n' > "$T/bin/fake-open"
chmod +x "$T/bin/fake-gh" "$T/bin/fake-open"
export MACBAK_OPEN="$T/bin/fake-open"

# A program that only waits, so a stand-in app can be running.
printf '#include <unistd.h>\nint main(void) { sleep(120); return 0; }\n' > "$T/wait.c"
cc -o "$T/wait" "$T/wait.c" || die "cc is needed for the stand-in apps"

# $1 where · $2 build · $3 version · $4 bundle id in Info.plist · $5 signing identity · $6 identifier in the signature
make_app() {
    local app="$1"
    mkdir -p "$app/Contents/MacOS"
    cp "$T/wait" "$app/Contents/MacOS/Macbak"
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Macbak</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleShortVersionString</key><string>%s</string><key>CFBundleVersion</key><string>%s</string></dict></plist>\n' \
        "$4" "$3" "$2" > "$app/Contents/Info.plist"
    codesign --force --sign "$5" -i "${6:-$4}" "$app" 2>/dev/null || die "cannot sign with $5"
}

# $1 folder to serve · the rest as make_app from $2 on: a release whose DMG holds that stand-in.
make_release() {
    local serve="$1" version="$3"
    mkdir -p "$serve" "$serve-stage"
    make_app "$serve-stage/$APP_NAME.app" "$2" "$3" "$4" "$5" "${6:-}"
    hdiutil create -volname "$APP_NAME" -srcfolder "$serve-stage" -fs HFS+ -format UDZO -ov "$serve/Macbak-$version.dmg" >/dev/null || die "hdiutil create failed"
    seal "$serve" "$version"
}
# The checksum file and the edition's settings, as the repository serves them.
seal() {
    (cd "$1" && shasum -a 256 "Macbak-$2.dmg" > "Macbak-$2.dmg.sha256")
    printf '# settings\nBUNDLE_ID=%s\nAPP_NAME=%s\nUPDATE=gh\nREPOSITORY=%s\nISSUES=%s\nMANAGED_LIST=managed.json\nCERT=%s\n' \
        "$BUNDLE_ID" "$APP_NAME" "$REPOSITORY" "$REPOSITORY" "$CERT" > "$1/internal.env"
}

mkdir "$T/real"
cp "$DMG" "$T/real/"
seal "$T/real" "$VERSION"
make_release "$T/good" 500 5.0 "$BUNDLE_ID" "$CERT" &
make_release "$T/adhoc" 500 5.0 "$BUNDLE_ID" - &
make_release "$T/plist" 500 5.0 "$BUNDLE_ID.other" "$CERT" "$BUNDLE_ID" &
wait

# --- Running a case ---------------------------------------------------------------------------------------------------

expect() { local what="$1"; shift; "$@" || BAD="$BAD; $what"; }
not() { ! "$@"; }
has() { grep -qF -e "$2" <<<"$1"; }
build_of() { pb "$1" "Print :CFBundleVersion" 2>/dev/null; }
# Every file's path and content, so any change to an app shows.
print_of() { (cd "$1" 2>/dev/null && find . -type f -print0 | sort -z | xargs -0 shasum | shasum); }
# No lock, hidden copy or download left behind.
clean() { [ -z "$(find "$PLACE" "$TMPDIR" -mindepth 1 -maxdepth 1 \( -name '.*' -o -name 'macbak-update.*' \))" ]; }
opened() { [ "$(cat "$OPEN_LOG")" = "$1" ]; }
unopened() { [ ! -s "$OPEN_LOG" ]; }
ended_pid() { (exit 0) & local pid=$!; wait "$pid"; echo "$pid"; }

# $1 build of the app already in place, or nothing for an empty place. $BEFORE is its print.
place() {
    PLACE="$OWN/place$2"
    export MACBAK_INSTALL_DIR="$PLACE"
    mkdir -p "$PLACE"
    APP="$PLACE/$APP_NAME.app"
    [ -z "$1" ] || make_app "$APP" "$1" 1.0 "$BUNDLE_ID" "$CERT"
    BEFORE="$(print_of "$APP")"
    : > "$OPEN_LOG"
    : > "$GH_LOG"
}
# $1 a release made above, or a folder of the case's own.
serve() { case "$1" in /*) SERVE="$1" ;; *) SERVE="$T/$1" ;; esac; export SERVE; TAG="v$2"; }
run() { OUTPUT="$("$@" 2>&1 </dev/null)"; STATUS=$?; LAST="$(tail -1 <<<"$OUTPUT")"; }
install_first() { MACBAK_GH="$T/bin/fake-gh" run bash "$INSTALL" "$REPOSITORY" "$TAG"; }
prepare() { MACBAK_GH="$T/bin/fake-gh" run bash "$INSTALL" --prepare "$REPOSITORY" "$TAG" "$APP"; NEW="${LAST#ready:}"; }
swap() { run bash "$INSTALL" --swap "$NEW" "$APP" "${1:-$(ended_pid)}"; }

succeeded() { expect "exit $STATUS: $LAST" [ "$STATUS" -eq 0 ]; }
# $1 part of the reason: refused, the old app as it was, nothing left behind.
refused() {
    expect "exit $STATUS instead of 1" [ "$STATUS" -eq 1 ]
    expect "reason was: $LAST" has "$LAST" "$1"
    expect "the app in place changed" [ "$(print_of "$APP")" = "$BEFORE" ]
    expect "something was left behind" clean
}

# In a folder of its own ($OWN: places, downloads, logs, programs), so cases run side by side.
try() {
    OWN="$T/case-$1"
    BAD=""
    export TMPDIR="$OWN/tmp" OPEN_LOG="$OWN/open.log" GH_LOG="$OWN/gh.log"
    mkdir -p "$TMPDIR" "$OWN/bin"
    "case_${1//-/_}"
    if [ -z "$BAD" ]; then echo "PASS $1"; else echo "FAIL $1: ${BAD#; }"; fi
}

# --- The cases --------------------------------------------------------------------------------------------------------

case_install() {
    place "" ""; serve real "$VERSION"; install_first
    succeeded
    expect "build $(build_of "$APP")" [ "$(build_of "$APP")" = "$BUILD" ]
    expect "the signature broke on the way" codesign --verify --deep --strict "$APP"
    expect "it was not opened" opened "$APP"
    expect "something was left behind" clean
    # Logged out and without access: each said apart, and nothing is made.
    place "" -out; GH_EXIT=4 install_first; refused "gh auth login"
    place "" -no; GH_EXIT=1 install_first; refused "권한"
    # One that does not open is taken away again: left there, the next try would find the same build in place and refuse.
    place "" -open; OPEN_EXIT=1 install_first; refused "열지 못했습니다"
}
case_update() {
    # Below any build an edition may start at.
    place 0 ""; serve real "$VERSION"; prepare
    succeeded
    expect "no app at $NEW" [ -d "$NEW" ]
    expect "preparing changed the app" [ "$(print_of "$APP")" = "$BEFORE" ]
    # The app is still quitting when this starts.
    sleep 1 & swap $!
    succeeded
    expect "build $(build_of "$APP")" [ "$(build_of "$APP")" = "$BUILD" ]
    expect "it was not opened, or with arguments" opened "$APP"
    expect "something was left behind" clean
}
case_reject_wrong_sha() {
    cp -R "$T/good" "$OWN/wrong-sha"; printf '%064d  Macbak-5.0.dmg\n' 0 > "$OWN/wrong-sha/Macbak-5.0.dmg.sha256"
    place 1 ""; serve "$OWN/wrong-sha" 5.0; prepare; refused "체크섬과 다릅니다"
}
case_reject_missing_sha() {
    cp -R "$T/good" "$OWN/no-sha"; rm "$OWN/no-sha/Macbak-5.0.dmg.sha256"
    place 1 ""; serve "$OWN/no-sha" 5.0; prepare; refused "체크섬 파일이 없어"
    : > "$OWN/no-sha/Macbak-5.0.dmg.sha256"; prepare; refused "체크섬과 다릅니다"
}
case_reject_other_certificate() {
    place 1 ""; serve adhoc 5.0; prepare; refused "인증서와 다릅니다"
    place "" -first; install_first; refused "인증서와 다릅니다"
    # An installed app without a certificate cannot say who may update it.
    place "" -adhoc; make_app "$APP" 1 1.0 "$BUNDLE_ID" -; BEFORE="$(print_of "$APP")"
    serve good 5.0; prepare; refused "서명을 확인하지 못해"
}
case_reject_older_build() {
    serve good 5.0
    place 501 ""; prepare; refused "빌드 501"
    place 500 -same; prepare; refused "빌드 500"
    place 501 -first; install_first; refused "빌드 501"
}
case_reject_version_mismatch() {
    mkdir -p "$OWN/renamed"; cp "$T/good/Macbak-5.0.dmg" "$OWN/renamed/Macbak-6.0.dmg"; seal "$OWN/renamed" 6.0
    place 1 ""; serve "$OWN/renamed" 6.0; prepare; refused "버전이 v6.0와 다릅니다"
}
case_reject_running() {
    serve good 5.0
    place 1 ""; prepare; "$APP/Contents/MacOS/Macbak" & local pid=$!
    swap; refused "실행 중입니다"
    install_first; refused "실행 중입니다"
    kill "$pid"; wait "$pid" 2>/dev/null
}
case_reject_other_bundle_id() {
    serve good 5.0
    place "" ""; make_app "$APP" 1 1.0 com.example.other "$CERT"; BEFORE="$(print_of "$APP")"
    install_first; refused "다른 곳에서 받은 앱이 있습니다"
    expect "an app was opened" unopened
}
case_reject_unwritable_folder() {
    serve good 5.0
    place 1 ""; prepare; chmod a-w "$PLACE"; swap; chmod u+w "$PLACE"; refused "쓸 수 없습니다"
    place 1 -first; chmod a-w "$PLACE"; install_first; chmod u+w "$PLACE"; refused "쓸 수 없습니다"
}
case_swap_failure_restores() {
    serve good 5.0
    place 1 ""; prepare; OPEN_EXIT=1 swap; refused "열지 못했습니다"
    # Told to stop while the new app is already in place but not yet opened.
    place 1 -signal; prepare
    OPEN_TAKES=2 bash "$INSTALL" --swap "$NEW" "$APP" "$(ended_pid)" >/dev/null 2>&1 & local pid=$! waited=0
    while [ ! -s "$OPEN_LOG" ] && [ "$waited" -lt 100 ]; do sleep 0.1; waited=$((waited + 1)); done
    expect "the new app was not in place yet" [ "$(build_of "$APP")" = 500 ]
    kill -TERM "$pid"; wait "$pid"
    expect "the old app is not back" [ "$(print_of "$APP")" = "$BEFORE" ]
    expect "something was left behind" clean
}
case_quit_cancelled_changes_nothing() {
    serve good 5.0
    place 1 ""; prepare; sleep 30 & local pid=$!
    MACBAK_SWAP_WAIT=1 swap "$pid"
    refused "종료되지 않아"
    expect "an app was opened" unopened
    kill "$pid"; wait "$pid" 2>/dev/null
}
case_stopped_download_ends_gh() {
    serve good 5.0; place 1 ""
    # The app stops the script when its ten minutes are up; this gh would take thirty seconds.
    printf '#!/bin/bash\necho $$ > "$GH_LOG.pid"\nexec sleep 30\n' > "$OWN/bin/gh"; chmod +x "$OWN/bin/gh"
    MACBAK_GH="$OWN/bin/gh" bash "$INSTALL" --prepare "$REPOSITORY" "$TAG" "$APP" >/dev/null 2>&1 & local pid=$! waited=0
    while [ ! -s "$GH_LOG.pid" ] && [ "$waited" -lt 100 ]; do sleep 0.1; waited=$((waited + 1)); done
    waited=$SECONDS
    kill -TERM "$pid"; wait "$pid"
    expect "it ended only after gh" [ $((SECONDS - waited)) -lt 10 ]
    expect "gh still runs" not kill -0 "$(cat "$GH_LOG.pid")" 2>/dev/null
    expect "something was left behind" clean
}
case_gh_gets_no_token() {
    serve good 5.0; place 1 ""
    (export GH_HOST=h GH_TOKEN=secret GITHUB_TOKEN=secret GH_ENTERPRISE_TOKEN=secret GITHUB_ENTERPRISE_TOKEN=secret GH_DEBUG=api GH_FORCE_TTY=1
     prepare; install_first)
    expect "gh was not called" grep -q '^CALL' "$GH_LOG"
    expect "a token reached gh" not grep -qE '^(GH_HOST|GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN|GH_DEBUG|GH_FORCE_TTY)=' "$GH_LOG"
    expect "gh could ask questions" grep -qx 'GH_PROMPT_DISABLED=1' "$GH_LOG"
}
case_single_file_start() {
    serve good 5.0; place "" ""; mkdir "$OWN/empty"
    # As the install command does it: the script alone, on standard input, with gh found on PATH.
    ln -s "$T/bin/fake-gh" "$OWN/bin/gh"
    run env PATH="$OWN/bin:/usr/bin:/bin:/usr/sbin:/sbin" bash -c 'cd "$1" && cat "$2" | bash -s -- "$3" "$4"' _ "$OWN/empty" "$INSTALL" "$REPOSITORY" "$TAG"
    succeeded
    expect "build $(build_of "$APP")" [ "$(build_of "$APP")" = 500 ]
    # Cut short anywhere, it does nothing.
    place "" -cut
    run env PATH="$OWN/bin:/usr/bin:/bin:/usr/sbin:/sbin" bash -c 'head -c "$1" "$2" | bash -s -- "$3" "$4"' _ $(($(wc -c < "$INSTALL") - 12)) "$INSTALL" "$REPOSITORY" "$TAG"
    expect "a cut script installed something" [ ! -e "$APP" ]
}
case_reject_changed_after_prepare() {
    serve good 5.0
    place 1 ""; prepare; echo changed >> "$NEW/Contents/MacOS/Macbak"; swap; refused "인증서와 다릅니다"
    # Someone installed a newer one by hand meanwhile.
    place 1 -newer; prepare; rm -rf "$APP"; make_app "$APP" 900 9.0 "$BUNDLE_ID" "$CERT"; BEFORE="$(print_of "$APP")"
    swap; refused "빌드 900"
}
case_second_swap_is_refused() {
    serve good 5.0
    place 1 ""; prepare; sleep 30 & local pid=$!
    /usr/bin/shlock -f "$PLACE/.$APP_NAME.app.lock" -p "$pid"
    swap
    expect "the other run's lock is gone" [ -e "$PLACE/.$APP_NAME.app.lock" ]
    rm -f "$PLACE/.$APP_NAME.app.lock"
    refused "진행 중입니다"
    # The run that holds the lock opens the app.
    expect "an app was opened" unopened
    kill "$pid"; wait "$pid" 2>/dev/null
}
case_failure_reason_is_passed() {
    serve good 5.0
    place 1 ""; prepare; echo changed >> "$NEW/Contents/MacOS/Macbak"; swap
    refused "인증서와 다릅니다"
    expect "the old app was opened with: $(tr '\n' ' ' < "$OPEN_LOG")" opened "$APP
--args
--update-problem
$LAST"
}
case_two_first_installs() {
    serve good 5.0; place "" ""
    export MACBAK_GH="$T/bin/fake-gh"
    bash "$INSTALL" "$REPOSITORY" "$TAG" > "$OWN/one" 2>&1 & local one=$!
    bash "$INSTALL" "$REPOSITORY" "$TAG" > "$OWN/two" 2>&1 & local two=$! done=0
    wait "$one" && done=$((done + 1)); wait "$two" && done=$((done + 1))
    unset MACBAK_GH
    expect "$done installs said they succeeded: $(tail -1 "$OWN/one") / $(tail -1 "$OWN/two")" [ "$done" -eq 1 ]
    expect "the app is damaged" codesign --verify --deep --strict "$APP"
    expect "it was opened more than once" opened "$APP"
    expect "something was left behind" clean
}
case_reject_other_plist_id() {
    serve plist 5.0
    place 1 ""; prepare; refused "번들 ID가 다릅니다"
    place "" -first; install_first; refused "번들 ID가 다릅니다"
}
case_leftover_is_restored() {
    serve good 5.0
    # The power went out with the old app moved aside and nothing in its place; the lock names a process that is gone.
    place 501 ""; mv "$APP" "$PLACE/.$APP_NAME.app.old"; echo 99999999 > "$PLACE/.$APP_NAME.app.lock"
    mkdir "$PLACE/.$APP_NAME.app.new"
    install_first; refused "빌드 501"
    place 1 -update; mv "$APP" "$PLACE/.$APP_NAME.app.old"
    install_first; succeeded
    expect "build $(build_of "$APP")" [ "$(build_of "$APP")" = 500 ]
    expect "something was left behind" clean
    # Or right after the new one took its place.
    place 1 -after; make_app "$PLACE/.$APP_NAME.app.old" 0 0.9 "$BUNDLE_ID" "$CERT"
    install_first; succeeded
    expect "something was left behind" clean
}
case_uses_the_given_gh() {
    serve good 5.0; place 1 ""
    printf '#!/bin/bash\necho "WRONG" >> "$GH_LOG"\nexit 1\n' > "$OWN/bin/gh"; chmod +x "$OWN/bin/gh"
    PATH="$OWN/bin:$PATH" prepare
    succeeded
    rm -rf "$(dirname "$NEW")"
    PATH="$OWN/bin:$PATH" install_first
    succeeded
    expect "another gh was called" not grep -q WRONG "$GH_LOG"
    # Nor may anything else there stand in for the system's tools: with this codesign every app would pass.
    printf '#!/bin/bash\necho "WRONG" >> "$GH_LOG"\n' > "$OWN/bin/codesign"; chmod +x "$OWN/bin/codesign"
    place 1 -tools; serve adhoc 5.0; PATH="$OWN/bin:$PATH" prepare; refused "인증서와 다릅니다"
    expect "another codesign was called" not grep -q WRONG "$GH_LOG"
    # The app always names one; without it an update must not pick whatever is on PATH.
    place 1 -none; PATH="$OWN/bin:$PATH" run bash "$INSTALL" --prepare "$REPOSITORY" "$TAG" "$APP"
    refused "GitHub CLI"
    expect "another gh was called" not grep -q WRONG "$GH_LOG"
}

CASES=(install update reject-wrong-sha reject-missing-sha reject-other-certificate reject-older-build reject-version-mismatch
       reject-running reject-other-bundle-id reject-unwritable-folder swap-failure-restores quit-cancelled-changes-nothing
       stopped-download-ends-gh gh-gets-no-token single-file-start reject-changed-after-prepare second-swap-is-refused failure-reason-is-passed
       two-first-installs reject-other-plist-id leftover-is-restored uses-the-given-gh)
# Seven at a time: a case mostly waits for hdiutil.
running=0
for name in "${CASES[@]}"; do
    (try "$name") > "$T/$name.result" 2> "$T/$name.errors" &
    running=$((running + 1))
    [ $((running % 7)) -ne 0 ] || wait
done
wait
FAILED=0
for name in "${CASES[@]}"; do
    # A case that ended without a word failed too.
    cat "$T/$name.errors" >&2
    grep -E '^(PASS|FAIL) ' "$T/$name.result" || echo "FAIL $name: it did not finish"
    grep -q '^PASS ' "$T/$name.result" || FAILED=$((FAILED + 1))
done
[ "$FAILED" -eq 0 ] || { echo "CHECK-INSTALL FAILED ($FAILED)"; exit 1; }
echo "CHECK-INSTALL OK"
