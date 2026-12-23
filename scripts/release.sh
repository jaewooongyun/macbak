#!/bin/bash
# Prepares a release without publishing it: builds the signed DMG, checks the build number against the public feed,
# makes the Sparkle appcast with the notes embedded, and scans everything that will go public. It ends by printing the
# tag and GitHub release commands for a person to run.
#
#   MACBAK_RELEASE_SCANNER=<scanner> scripts/release.sh [--first-updater-release] [--binaries-checked]
#   scripts/release.sh --self-test
#
# The notes are always ReleaseNotes/v<version>.md, the file the app bundles and shows; the built app checks its format
# first. The appcast gets a copy without the <!-- … --> screen-icon comments; the GitHub release gets the file as it is
# (GitHub hides comments).
#
# The scanner lives outside this repository (its word list must not be published): it gets file paths as arguments and
# exits 0 only when they are clean. --first-updater-release accepts a missing public feed (HTTP 404), which happens once,
# for the first release after 0.1.0; any other failure to read the feed stops the release. --binaries-checked says a
# person has looked at the changed binary files (screenshots, icons), which no scan can read.
#
# An edition (scripts/edition.sh) goes to its own private repository with gh instead: no feed, appcast, EdDSA signature or
# outside scanner, but a checksum file, a real run of its installer (check-install.sh) and five checks of its own: its
# settings are committed, every push address is that repository, both repositories are private, the tag is not another
# commit's, and the version and build number are above the latest release's. --first-updater-release then stands for the first release
# in that repository.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/.build/artifacts/sparkle/Sparkle/bin"
source "$ROOT/scripts/edition.sh"
# The release certificate, pinned in edition.sh. macOS ties the app's permissions (such as Finder control) to it, so a
# release signed with a recreated certificate would make every user grant them again.
SIGN_REQUIREMENT="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$(printf '%s' "$CERT" | tr 'A-F' 'a-f')\""

die() { echo "release: $*" >&2; exit 1; }

# Home path, account name or private key header in any of the files. Patterns are built here so this file holds none.
scan_paths() {
    local key="BEGIN [A-Z ]*PRIVATE[ ]KEY" hits
    # Two searches: grep takes one pattern syntax per run, and -F given after -E would make the key pattern literal.
    hits="$({ grep -lE -e "$key" "$@"; grep -lF -e "$HOME" -e "$(id -un)" "$@"; } 2>/dev/null | sort -u || true)"
    [ -z "$hits" ] || { printf 'release: local path, account name or private key in:\n%s\n' "$hits" >&2; return 1; }
}

# Any mail address other than GitHub's no-reply form and the public example and co-author addresses. git@github.com is
# the login in every SSH address of GitHub, not somebody's mail.
scan_mail() {
    local found
    found="$(grep -hoE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$@" 2>/dev/null \
        | grep -vE '@users\.noreply\.github\.com$|^noreply@anthropic\.com$|^git@github\.com$|@example\.(com|org)$' || true)"
    [ -z "$found" ] || { echo "release: mail address outside the allowed forms ($(printf '%s\n' "$found" | wc -l | tr -d ' ') found)" >&2; return 1; }
}

# $1 the app's SUPublicEDKey · $2 the public key of the keychain's signing key · $3 the appcast's enclosure signature.
# generate_appcast only warns when the keychain key differs from the app's, and then leaves the update unsigned, which
# installed copies refuse. Keeping the two keys equal is also this project's rule, so each release is signed with the key
# the previous one shipped.
signature_gate() {
    [ -n "$1" ] && [ "$1" = "$2" ] || { echo "release: the keychain's EdDSA key is not the one in the app's SUPublicEDKey" >&2; return 1; }
    [ -n "$3" ] || { echo "release: the appcast's update carries no EdDSA signature" >&2; return 1; }
}

run_scanner() {
    [ -n "${MACBAK_RELEASE_SCANNER:-}" ] && [ -x "$MACBAK_RELEASE_SCANNER" ] || { echo "release: MACBAK_RELEASE_SCANNER is not set to a program" >&2; return 2; }
    "$MACBAK_RELEASE_SCANNER" "$@" >&2 || { echo "release: the scanner refused the release files" >&2; return 1; }
}

# $1 curl exit · $2 HTTP status · $3 feed file · $4 new build · $5 "first" when --first-updater-release
feed_gate() {
    [ "$1" -eq 0 ] || { echo "release: could not read the public feed (curl $1)" >&2; return 1; }
    if [ "$2" = 404 ]; then
        [ "$5" = first ] && { echo "release: no public feed yet; first updater release" >&2; return 0; }
        echo "release: the public feed is missing (404); pass --first-updater-release only for the first updater release" >&2
        return 1
    fi
    [ "$2" = 200 ] || { echo "release: the public feed answered HTTP $2" >&2; return 1; }
    local latest
    latest="$(xmllint --xpath '//*[local-name()="version"]/text()' "$3" 2>/dev/null | tr -s ' \n' '\n' | sort -n | tail -1)"
    [[ "$latest" =~ ^[0-9]+$ ]] || { echo "release: could not read a build number from the public feed" >&2; return 1; }
    [ "$4" -gt "$latest" ] || { echo "release: build $4 is not newer than the published build $latest" >&2; return 1; }
}

# --- An edition's own checks ---

# $1 the repository's folder · then the edition's files: each is in the commit being released, as it is on disk. `git status`
# says nothing of them while they are only ignored.
edition_committed() {
    local folder="$1" file
    shift
    for file in "$@"; do
        # Of a link, git holds only where it points.
        [ ! -L "$file" ] && git -C "$folder" ls-files --error-unmatch -- "$file" >/dev/null 2>&1 && git -C "$folder" diff --quiet HEAD -- "$file" \
            || { echo "release: $file is not committed (git add -f)" >&2; return 1; }
    done
}

# $1 the repository's folder · $2 owner/name: every address `git push origin` writes to is that repository.
pushes_only_to() {
    local addresses address want
    addresses="$(git -C "$1" remote get-url --push --all origin 2>/dev/null)" && [ -n "$addresses" ] || { echo "release: there is no origin to push to" >&2; return 1; }
    want="$(tr 'A-Z' 'a-z' <<<"$2")"
    while IFS= read -r address; do
        address="$(tr 'A-Z' 'a-z' <<<"$address")"
        case "${address%.git}" in
            "https://github.com/$want" | "git@github.com:$want" | "ssh://git@github.com/$want") ;;
            *) echo "release: origin also pushes somewhere other than $2" >&2; return 1 ;;
        esac
    done <<<"$addresses"
}

# $1 gh's exit · $2 the repository's "private" value · $3 owner/name. The outside word scan is skipped only because nobody
# outside can read these.
private_gate() {
    [ "$1" -eq 0 ] && [ "$2" = true ] || { echo "release: $3 is not a private repository, or could not be read" >&2; return 1; }
}

# $1 gh's exit for the release list · $2 how many are published · $3 the latest release's BUILD · $4 new build · $5 "first"
# The tag names the version people see, so the build number comes from the sources at that tag.
edition_build_gate() {
    [ "$1" -eq 0 ] && [[ "$2" =~ ^[0-9]+$ ]] || { echo "release: could not read the repository's releases" >&2; return 1; }
    if [ "$2" -eq 0 ]; then
        [ "$5" = first ] && { echo "release: no release yet; first one" >&2; return 0; }
        echo "release: the repository has no release; pass --first-updater-release only for the first one" >&2
        return 1
    fi
    [[ "$3" =~ ^[0-9]+$ ]] || { echo "release: could not read the latest release's build number" >&2; return 1; }
    [ "$4" -gt "$3" ] || { echo "release: build $4 is not newer than the published build $3" >&2; return 1; }
}

# $1 the latest release's tag · $2 the new version: above it number by number, as the app compares them
# (ReleaseNotes.isOlder); installed copies would never offer it otherwise.
version_rises() {
    local form='^[0-9]+(\.[0-9]+)*$' IFS=. old new i
    if [[ "${1#v}" =~ $form ]] && [[ "$2" =~ $form ]]; then
        old=(${1#v}) new=($2)
        for ((i = 0; i < ${#old[@]} || i < ${#new[@]}; i++)); do
            [ $((10#${new[i]:-0})) -le $((10#${old[i]:-0})) ] || return 0
            [ $((10#${new[i]:-0})) -eq $((10#${old[i]:-0})) ] || break
        done
    fi
    echo "release: version $2 is not above the latest release, $1" >&2
    return 1
}

# $1 the repository's folder · $2 the tag: free, or already on the commit being released. A copy of the public repository
# may hold that repository's tags, and publishing one of them would release its commit, which has no edition.
tag_is_ours() {
    local at
    at="$(git -C "$1" rev-parse -q --verify "refs/tags/$2^{commit}")" || return 0
    [ "$at" = "$(git -C "$1" rev-parse HEAD)" ] || { echo "release: $2 is already the tag of another commit" >&2; return 1; }
}

gh_api() { gh api --hostname github.com "$@" 2>/dev/null </dev/null; }

# Not strict UTF-8, so no text scan can read it. macOS iconv lets some invalid sequences through, so Python decodes it.
is_binary() { ! python3 -I -c 'import sys; open(sys.argv[1], encoding="utf-8").read()' "$1" 2>/dev/null; }

# The GitHub Releases address whose prefix the enclosure URLs are cut from.
feed_url_ok() {
    [[ "$1" =~ ^https://github\.com/([A-Za-z0-9-]+)/([A-Za-z0-9._-]+)/releases/latest/download/appcast\.xml$ ]] \
        && [ "${BASH_REMATCH[2]}" != . ] && [ "${BASH_REMATCH[2]}" != .. ]
}

# The notes as Sparkle shows them: without <!-- … --> comments (even across lines) or the spaces they leave at line ends.
strip_note_comments() { perl -0777 -pe 's/<!--.*?-->//gs; s/[ \t]+$//mg' "$1"; }

# The first line a reader sees in the appcast: past the title, blank lines and comment-only lines.
first_note_line() { strip_note_comments "$1" | grep -m1 -vE '^[[:space:]]*(#|$)' || true; }

# This version's notes in the repository, or a failure when they are not written yet.
pick_notes() {
    local path="$1/ReleaseNotes/v$2.md"
    [ -f "$path" ] || return 1
    echo "$path"
}

# Only the two options; the notes are no longer an argument, so anything else is a mistake.
parse_args() {
    FIRST=""
    BINARIES_CHECKED=""
    local arg
    for arg in "$@"; do
        case "$arg" in
            --first-updater-release) FIRST=first ;;
            --binaries-checked) BINARIES_CHECKED=yes ;;
            *) return 1 ;;
        esac
    done
}

check_signature() {
    codesign --verify --deep --strict "$1" 2>/dev/null && codesign --verify -R="$SIGN_REQUIREMENT" "$1" 2>/dev/null \
        || { echo "release: $1 is not signed with the release certificate" >&2; return 1; }
}

# The app and Sparkle's two helpers run with the hardened runtime: without it, code running as the user could load
# itself into the app through DYLD_* variables and use the app's permissions.
has_runtime() { codesign -dv "$1" 2>&1 | grep -E '^CodeDirectory ' | grep -q 'runtime'; }
# Every rpath of a binary, whole (paths may hold spaces), from `otool -l` output on stdin.
rpath_lines() { sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p'; }
# Succeeds when one of the rpaths on stdin is neither the bundle's own folder nor SIP-protected /usr/lib/swift.
has_foreign_rpath() { rpath_lines | grep -vxF -e "@executable_path/../Frameworks" -e /usr/lib/swift | grep -q .; }
# The Apple Events entitlement set to true, not only named.
allows_apple_events() {
    local json
    json="$(codesign -d --entitlements - --xml "$1" 2>/dev/null | plutil -convert json -o - -)" || return 1
    grep -qF '"com.apple.security.automation.apple-events":true' <<<"$json"
}
check_runtime() {
    local code
    for code in "$1" "$1/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate" \
                "$1/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app"; do
        [ -e "$code" ] || { echo "release: $code is missing" >&2; return 1; }
        has_runtime "$code" || { echo "release: $code is not signed with the hardened runtime" >&2; return 1; }
    done
    # Library validation is off, so an rpath outside the bundle and SIP would let a planted Sparkle.framework load first.
    local load
    load="$(otool -l "$1/Contents/MacOS/Macbak")" || { echo "release: otool could not read $1" >&2; return 1; }
    if has_foreign_rpath <<<"$load"; then
        echo "release: $1 searches for libraries outside its bundle and /usr/lib/swift" >&2; return 1
    fi
    # Without this the app cannot ask Finder or a browser anything; library validation's absence already stops it starting.
    allows_apple_events "$1" || { echo "release: $1 lacks the Apple Events entitlement (true)" >&2; return 1; }
}

self_test() {
    local t fails=0
    t="$(mktemp -d)"
    trap 'rm -rf "$t"' RETURN
    expect() { if "${@:2}" 2>/dev/null; then r=pass; else r=fail; fi; [ "$r" = "$1" ] || { echo "FAIL: expected $1: ${*:2}"; fails=$((fails + 1)); }; }

    echo "Macbak release notes" > "$t/clean.txt"
    printf 'built in %s/macbak\n' "$HOME" > "$t/home.txt"
    printf 'user %s\n' "$(id -un)" > "$t/user.txt"
    printf '%s%s\n' "-----BEGIN OPENSSH PRIVATE" " KEY-----" > "$t/key.txt"
    expect pass scan_paths "$t/clean.txt"
    expect fail scan_paths "$t/home.txt"
    expect fail scan_paths "$t/user.txt"
    expect fail scan_paths "$t/key.txt"
    expect fail scan_paths "$t/clean.txt" "$t/key.txt"

    printf 'git@github.com:owner/app.git\nAuthor <1+someone@users.noreply.github.com>\nCo-Authored-By: Claude <noreply@anthropic.com>\nLibrary/CloudStorage/me@example.com\n' > "$t/ok-mail.txt"
    printf 'Author <someone@%s.test>\n' corp > "$t/bad-mail.txt"
    expect pass scan_mail "$t/ok-mail.txt"
    expect fail scan_mail "$t/bad-mail.txt"
    printf 'someone.git@%s.com\n' github > "$t/github-mail.txt"
    expect fail scan_mail "$t/github-mail.txt"
    expect fail scan_mail "$t/ok-mail.txt" "$t/bad-mail.txt"

    printf '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><sparkle:version>3</sparkle:version></item><item><sparkle:version>4</sparkle:version></item></channel></rss>\n' > "$t/feed.xml"
    echo '<rss><channel><item>' > "$t/broken.xml"
    expect pass feed_gate 0 404 "$t/none" 5 first
    expect fail feed_gate 0 404 "$t/none" 5 ""
    expect fail feed_gate 6 000 "$t/none" 5 first
    expect fail feed_gate 0 500 "$t/feed.xml" 5 first
    expect fail feed_gate 0 200 "$t/broken.xml" 5 ""
    expect fail feed_gate 0 200 "$t/feed.xml" 4 ""
    expect pass feed_gate 0 200 "$t/feed.xml" 5 ""

    printf '#!/bin/bash\ntouch "%s/called"\nexit 0\n' "$t" > "$t/scanner-ok"
    printf '#!/bin/bash\nexit 1\n' > "$t/scanner-bad"
    chmod +x "$t/scanner-ok" "$t/scanner-bad"
    MACBAK_RELEASE_SCANNER="" expect fail run_scanner "$t/clean.txt"
    MACBAK_RELEASE_SCANNER="$t/scanner-bad" expect fail run_scanner "$t/clean.txt"
    MACBAK_RELEASE_SCANNER="$t/scanner-ok" expect pass run_scanner "$t/clean.txt"
    [ -e "$t/called" ] || { echo "FAIL: the scanner was not run"; fails=$((fails + 1)); }

    expect fail signature_gate "key-a" "key-b" "sig"
    expect fail signature_gate "" "" "sig"
    expect fail signature_gate "key-a" "key-a" ""
    expect pass signature_gate "key-a" "key-a" "sig"

    printf '\x89PNG\r\n\x1a\n\0\0' > "$t/image.bin"
    { for _ in $(seq 2000); do echo "text line"; done; printf '\x89\n'; } > "$t/text-then-binary.bin"
    : > "$t/empty.txt"
    printf '\n\n\n' > "$t/blank.txt"
    printf 'text\n\xf4\x90\x80\x80\n' > "$t/out-of-range.bin"
    expect pass is_binary "$t/image.bin"
    expect pass is_binary "$t/text-then-binary.bin"
    expect pass is_binary "$t/out-of-range.bin"
    expect fail is_binary "$t/clean.txt"
    expect fail is_binary "$t/empty.txt"
    expect fail is_binary "$t/blank.txt"

    expect pass feed_url_ok "https://github.com/owner/repo/releases/latest/download/appcast.xml"
    expect fail feed_url_ok "http://github.com/owner/repo/releases/latest/download/appcast.xml"
    expect fail feed_url_ok "https://github.com/owner/r?x/releases/latest/download/appcast.xml"
    expect fail feed_url_ok "https://github.com/owner/repo/releases/latest/download/appcast.xml#x"
    expect fail feed_url_ok "https://github.com/owner/../releases/latest/download/appcast.xml"
    expect pass feed_url_ok "https://github.com/owner/repo.name/releases/latest/download/appcast.xml"

    cp /usr/bin/true "$t/probe"
    codesign --force --sign - "$t/probe" 2>/dev/null
    expect fail check_signature "$t/probe"
    # Two samples that differ only in the runtime flag; check_runtime asks has_runtime of the app and both helpers.
    cp /usr/bin/true "$t/with-runtime"
    cp /usr/bin/true "$t/without-runtime"
    codesign --force --options runtime --sign - "$t/with-runtime" 2>/dev/null
    codesign --force --sign - "$t/without-runtime" 2>/dev/null
    expect pass has_runtime "$t/with-runtime"
    expect fail has_runtime "$t/without-runtime"
    # rpaths read whole: a space inside a path, and a longer path that starts like an allowed one, are both foreign.
    printf '      cmd LC_RPATH\n  cmdsize 32\n         path /usr/lib/swift (offset 12)\n      cmd LC_RPATH\n  cmdsize 48\n         path @executable_path/../Frameworks (offset 12)\n' > "$t/rpaths-ok.txt"
    printf '         path /usr/lib/swift (offset 12)\n         path /usr/lib/swift extra (offset 12)\n' > "$t/rpaths-prefix.txt"
    printf '         path /Users/a b/lib (offset 12)\n' > "$t/rpaths-space.txt"
    expect fail has_foreign_rpath < "$t/rpaths-ok.txt"
    expect pass has_foreign_rpath < "$t/rpaths-prefix.txt"
    expect pass has_foreign_rpath < "$t/rpaths-space.txt"
    [ "$(rpath_lines < "$t/rpaths-space.txt")" = "/Users/a b/lib" ] || { echo "FAIL: rpath_lines cut a path at its space"; fails=$((fails + 1)); }
    # The Apple Events entitlement must be true: false and absent both fail.
    for v in true false; do
        printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.automation.apple-events</key><%s/></dict></plist>\n' "$v" > "$t/ae-$v.plist"
        cp /usr/bin/true "$t/ae-$v"
        codesign --force --entitlements "$t/ae-$v.plist" --sign - "$t/ae-$v" 2>/dev/null || true
    done
    expect pass allows_apple_events "$t/ae-true"
    expect fail allows_apple_events "$t/ae-false"
    expect fail allows_apple_events "$t/without-runtime"
    [[ "$SIGN_REQUIREMENT" =~ certificate\ leaf\ =\ H\"[0-9a-f]{40}\"$ ]] \
        || { echo "FAIL: the signing requirement did not pick up CERT from edition.sh"; fails=$((fails + 1)); }

    printf '# 제목입니다\n<!-- 맨 위의 주석 -->\n요약 줄입니다.\n\n## 공간 지도 · 디스크 <!-- rectangle.split.2x2 -->\n한 줄 설명입니다.\n<!-- 여러\n줄 -->\n' > "$t/notes.md"
    strip_note_comments "$t/notes.md" > "$t/stripped.md"
    ! grep -q -e '<!--' -e '-->' "$t/stripped.md" || { echo "FAIL: a comment survived strip_note_comments"; fails=$((fails + 1)); }
    grep -qx '## 공간 지도 · 디스크' "$t/stripped.md" || { echo "FAIL: a heading kept the space its comment left"; fails=$((fails + 1)); }
    grep -qx '한 줄 설명입니다.' "$t/stripped.md" || { echo "FAIL: strip_note_comments dropped text"; fails=$((fails + 1)); }
    [ "$(first_note_line "$t/notes.md")" = "요약 줄입니다." ] || { echo "FAIL: first_note_line did not skip the comment line"; fails=$((fails + 1)); }

    mkdir -p "$t/repo/ReleaseNotes"
    echo "# 제목" > "$t/repo/ReleaseNotes/v1.2.3.md"
    [ "$(pick_notes "$t/repo" 1.2.3)" = "$t/repo/ReleaseNotes/v1.2.3.md" ] || { echo "FAIL: pick_notes did not find v1.2.3.md"; fails=$((fails + 1)); }
    ! pick_notes "$t/repo" 1.2.4 >/dev/null || { echo "FAIL: pick_notes accepted a version without notes"; fails=$((fails + 1)); }

    expect pass parse_args
    expect pass parse_args --first-updater-release --binaries-checked
    expect fail parse_args notes.md
    expect fail parse_args --first-updater-release ReleaseNotes/v0.11.0.md
    expect fail parse_args --unknown

    # An edition's settings: committed, not only ignored or changed since.
    git init -q "$t/org"
    mkdir "$t/org/edition"
    echo 'edition/' > "$t/org/.gitignore"
    echo 'BUNDLE_ID=x' > "$t/org/edition/internal.env"
    echo '{}' > "$t/org/edition/list.json"
    org() { git -C "$t/org" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@" >/dev/null; }
    org add .gitignore
    org commit -q -m 1
    expect fail edition_committed "$t/org" "$t/org/edition/internal.env"
    org add -f edition/internal.env
    org commit -q -m 2
    expect pass edition_committed "$t/org" "$t/org/edition/internal.env"
    expect fail edition_committed "$t/org" "$t/org/edition/internal.env" "$t/org/edition/list.json"
    echo 'BUNDLE_ID=y' > "$t/org/edition/internal.env"
    expect fail edition_committed "$t/org" "$t/org/edition/internal.env"
    # Every push address counts, a second one too.
    expect fail pushes_only_to "$t/org" owner/app
    org remote add origin https://github.com/Owner/app.git
    expect pass pushes_only_to "$t/org" owner/app
    expect fail pushes_only_to "$t/org" owner/ap
    org remote set-url --add --push origin git@github.com:owner/app.git
    expect pass pushes_only_to "$t/org" owner/app
    org remote set-url --add --push origin https://github.com/someone/app.git
    expect fail pushes_only_to "$t/org" owner/app
    rm "$t/org/edition/internal.env"
    ln -s ../outside.env "$t/org/edition/internal.env"
    org add -f edition/internal.env
    org commit -q -m link
    expect fail edition_committed "$t/org" "$t/org/edition/internal.env"
    for rise in "v1.2.0 1.2.1" "v1.2.0 1.10" "v1.9 1.10.0" "v1.2 1.2.0.1" "v1.08 1.9"; do expect pass version_rises $rise; done
    for rise in "v1.2.0 1.2.0" "v1.2.0 1.2.0.0" "v1.2 1.2.0" "v1.10.0 1.9.9" "v2.0 1.9" "latest 1.0"; do expect fail version_rises $rise; done
    expect pass tag_is_ours "$t/org" v1.0
    org tag -a v1.0 -m 1
    expect pass tag_is_ours "$t/org" v1.0
    org commit -q --allow-empty -m 3
    expect fail tag_is_ours "$t/org" v1.0
    expect pass private_gate 0 true owner/app
    expect fail private_gate 0 false owner/app
    expect fail private_gate 0 "" owner/app
    expect fail private_gate 1 true owner/app
    expect pass edition_build_gate 0 3 17 18 ""
    expect fail edition_build_gate 0 3 18 18 ""
    expect fail edition_build_gate 0 3 "" 18 first
    expect pass edition_build_gate 0 0 "" 18 first
    expect fail edition_build_gate 0 0 "" 18 ""
    expect fail edition_build_gate 1 0 "" 18 first
    expect fail edition_build_gate 0 "" "" 18 first

    [ "$fails" -eq 0 ] || { echo "SELF-TEST FAILED ($fails)"; return 1; }
    echo "SELF-TEST OK"
}

if [ "${1:-}" = --self-test ]; then
    self_test
    exit
fi

USAGE="usage: MACBAK_RELEASE_SCANNER=<scanner> scripts/release.sh [--first-updater-release] [--binaries-checked] (the notes are ReleaseNotes/v<version>.md; an edition needs no scanner)"
parse_args "$@" || die "$USAGE"
[ -z "${MACBAK_EDITION:-}" ] || die "MACBAK_EDITION is for tests; a release reads edition/internal.env"
cd "$ROOT"
if [ -z "$EDITION" ]; then
    [ -n "${MACBAK_RELEASE_SCANNER:-}" ] && [ -x "$MACBAK_RELEASE_SCANNER" ] || die "set MACBAK_RELEASE_SCANNER to the outside scanner first"
fi
[ -z "$(git status --porcelain)" ] || die "commit or stash local changes first; the release must match a commit"
if [ -n "$EDITION" ]; then
    edition_committed "$ROOT" "$EDITION" "$MANAGED_LIST" || die "commit the edition's settings first"
    pushes_only_to "$ROOT" "$REPOSITORY" || die "point origin at $REPOSITORY only"
    for repository in "$REPOSITORY" "$ISSUES"; do
        status=0
        answer="$(gh_api "repos/$repository" --jq .private)" || status=$?
        private_gate "$status" "$answer" "$repository" || die "an edition is released only among private repositories"
    done
fi

DIST="${MACBAK_DIST:-$ROOT/dist}"
MACBAK_DIST="$DIST" bash scripts/make-dmg.sh
APP="$DIST/$APP_NAME.app"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION="$(pb CFBundleShortVersionString)"
BUILD="$(pb CFBundleVersion)"
if [ -n "$EDITION" ]; then
    [ "$(pb MacbakUpdate 2>/dev/null || true)" = "$UPDATE" ] || die "this build does not update itself; it was not signed with the edition's certificate"
    tag_is_ours "$ROOT" "v$VERSION" || die "delete the tag if it came from the public repository, or raise VERSION and BUILD in scripts/build-app.sh"
else
    FEED="$(pb SUFeedURL 2>/dev/null || true)"
    [ -n "$FEED" ] || die "this build has no update feed; it was not signed with the release certificate"
    feed_url_ok "$FEED" || die "SUFeedURL is not a GitHub Releases latest-asset HTTPS address: $FEED"
fi
check_signature "$APP"
check_runtime "$APP"
DMG="$DIST/Macbak-$VERSION.dmg"
NOTES="$(pick_notes "$ROOT" "$VERSION")" || die "write ReleaseNotes/v$VERSION.md first (see docs/development.md)"
"$APP/Contents/MacOS/Macbak" --check-release-notes "$NOTES" || die "ReleaseNotes/v$VERSION.md does not follow the notes format"

WORK="$(mktemp -d)"
trap 'hdiutil detach "$WORK/mnt" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

# What an installed copy reads to update itself: the appcast, or the checksum beside an edition's DMG.
if [ -n "$EDITION" ]; then
    status=0 previous=""
    published="$(gh_api "repos/$REPOSITORY/releases?per_page=100" --jq '[.[] | select(.draft | not)] | length')" || status=$?
    if [ "$status" -eq 0 ] && [ "$published" != 0 ]; then
        latest="$(gh_api "repos/$REPOSITORY/releases/latest" --jq .tag_name)" || latest=""
        [ -z "$latest" ] || previous="$(gh_api -H "Accept: application/vnd.github.raw" "repos/$REPOSITORY/contents/scripts/build-app.sh?ref=$latest" | sed -n 's/^BUILD=//p')" || previous=""
    fi
    edition_build_gate "$status" "$published" "$previous" "$BUILD" "$FIRST"
    [ "$published" = 0 ] || version_rises "$latest" "$VERSION" || die "raise VERSION and BUILD in scripts/build-app.sh"
    mkdir "$WORK/dmg"
    cp "$DMG" "$WORK/dmg/"
    UPDATE_FILE="$WORK/Macbak-$VERSION.dmg.sha256"
    (cd "$WORK/dmg" && shasum -a 256 "Macbak-$VERSION.dmg") > "$UPDATE_FILE"
    bash scripts/check-install.sh "$WORK/dmg" >&2 || die "tools/install.sh does not install this DMG"
else
    set +e
    STATUS="$(curl -sS -L --proto =https --max-time 60 -o "$WORK/public.xml" -w '%{http_code}' "$FEED")"
    CURL=$?
    set -e
    feed_gate "$CURL" "$STATUS" "$WORK/public.xml" "$BUILD" "$FIRST"

    mkdir "$WORK/feed"
    cp "$DMG" "$WORK/feed/"
    strip_note_comments "$NOTES" > "$WORK/feed/Macbak-$VERSION.md"
    "$BIN/generate_appcast" --account macbak --download-url-prefix "${FEED%/latest/download/*}/download/v$VERSION/" \
        --embed-release-notes --maximum-deltas 0 "$WORK/feed" >&2
    UPDATE_FILE="$WORK/feed/appcast.xml"
    FIRST_LINE="$(first_note_line "$NOTES")"
    # -e: a Markdown bullet ("- Fixed …") would otherwise be read as an option.
    [ -n "$FIRST_LINE" ] && grep -qF -e "$FIRST_LINE" "$UPDATE_FILE" || die "the appcast does not carry the release notes"
    grep -q "<sparkle:version>$BUILD</sparkle:version>" "$UPDATE_FILE" || die "the appcast does not name build $BUILD"
    APP_KEY="$(pb SUPublicEDKey)"
    KEYCHAIN_KEY="$("$BIN/generate_keys" --account macbak -p 2>/dev/null | tail -1 || true)"
    SIGNATURE="$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$UPDATE_FILE" 2>/dev/null || true)"
    signature_gate "$APP_KEY" "$KEYCHAIN_KEY" "$SIGNATURE" \
        || die "the update is not signed for installed copies; restore the EdDSA key from its backup (generate_keys --account macbak -f)"
    "$BIN/sign_update" --account macbak --verify "$DMG" "$SIGNATURE" >/dev/null 2>&1 || die "the update's EdDSA signature does not verify"
fi

# What goes out: changed sources and commit records since the last tag, the notes, the update file and the DMG's app. An
# edition's commit records leave out who wrote them: only colleagues read them, and an account name there is no leak.
PREV="$(git describe --tags --abbrev=0 2>/dev/null || true)"
SOURCES=()
while IFS= read -r -d '' f; do SOURCES+=("$ROOT/$f"); done \
    < <(if [ -n "$PREV" ]; then git diff -z --name-only --diff-filter=d "$PREV" HEAD; else git ls-files -z; fi)
RECORD='%an <%ae>%n%cn <%ce>%n%B'
[ -z "$EDITION" ] || RECORD='%B'
git log --format="$RECORD" ${PREV:+"$PREV..HEAD"} > "$WORK/commits.txt"
mkdir "$WORK/mnt"
hdiutil attach -readonly -nobrowse -mountpoint "$WORK/mnt" "$DMG" >/dev/null
check_runtime "$WORK/mnt/$APP_NAME.app"
cp "$WORK/mnt/$APP_NAME.app/Contents/Info.plist" "$WORK/Info.plist"
strings -a "$WORK/mnt/$APP_NAME.app/Contents/MacOS/Macbak" > "$WORK/macbak-strings.txt"
find "$WORK/mnt/$APP_NAME.app" -type f -perm -u+x -exec strings -a {} + > "$WORK/bundle-strings.txt"
hdiutil detach "$WORK/mnt" >/dev/null

OURS=("$WORK/commits.txt" "$NOTES" "$UPDATE_FILE" "$WORK/Info.plist" "$WORK/macbak-strings.txt")
BINARIES=()
for f in ${SOURCES[@]+"${SOURCES[@]}"}; do
    if is_binary "$f"; then BINARIES+=("$f"); else OURS+=("$f"); fi
done
if [ "${#BINARIES[@]}" -gt 0 ] && [ -z "$BINARIES_CHECKED" ]; then
    printf 'release: no scan reads these changed binary files; look at each, then run again with --binaries-checked:\n' >&2
    printf '  %s\n' "${BINARIES[@]#"$ROOT/"}" >&2
    exit 1
fi
if [ -z "$EDITION" ]; then
    # Sparkle's own binaries carry their authors' contact strings, so the mail rule reads only what this project wrote.
    scan_mail "${OURS[@]}" || die "release files hold a mail address"
fi
scan_paths "${OURS[@]}" "$WORK/bundle-strings.txt" || die "release files hold local details"
if [ -z "$EDITION" ]; then
    run_scanner "${OURS[@]}" "$WORK/bundle-strings.txt" || die "the outside scan failed"
fi

OUT="$DIST/release/v$VERSION"
rm -rf "$OUT"
mkdir -p "$OUT"
cp "$DMG" "$UPDATE_FILE" "$OUT/"
cp "$NOTES" "$OUT/notes.md"
# An edition's commands name the repository, so gh cannot pick another one from the folder's remotes.
REPO_OPTION=""
[ -z "$EDITION" ] || REPO_OPTION=" --repo github.com/$REPOSITORY"
printf '\nReady: %s\nPublish by hand, in this order:\n' "$OUT"
printf '  %s\n' "git tag -a v$VERSION -m \"$APP_NAME $VERSION\"" "git push origin v$VERSION" \
    "gh release create v$VERSION$REPO_OPTION --draft --title \"$APP_NAME $VERSION\" --notes-file \"$OUT/notes.md\" \"$OUT/Macbak-$VERSION.dmg\" \"$OUT/$(basename "$UPDATE_FILE")\"" \
    "gh release edit v$VERSION$REPO_OPTION --draft=false"
