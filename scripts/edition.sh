# shellcheck shell=bash
# Read by build-app.sh, make-dmg.sh and release.sh, with ROOT set: which build this is.
#
# Without edition/internal.env it is the public one, with the values below. An organization that builds its own copy from
# a private repository commits that file (`git add -f`: edition/.gitignore keeps it out of this repository) with KEY=value lines.
# Every key is required, an unknown one stops the build, and no line runs as shell code:
#
#   BUNDLE_ID     the app's identifier, other than the public build's, so the two keep apart settings and permissions
#   APP_NAME      the app's folder and display name, in ASCII letters, digits, spaces and hyphens; the program inside
#                 and the DMG stay "Macbak". The public build's name is allowed: then a Mac holds one of the two, and
#                 install.sh asks for the public one to be removed first
#   UPDATE        gh: the app asks GitHub's own CLI for new releases, so a private repository works with each person's login
#   REPOSITORY    owner/name on github.com that holds this source and its releases
#   ISSUES        owner/name on github.com where problem reports go; both repositories must be private to release
#   MANAGED_LIST  a JSON file beside this one: more security and management software to protect
#                 (Sources/Macbak/Cleanup/ManagedList.swift says how names match)
#   CERT          SHA-1 of the self-signed code signing certificate; updates install only from builds signed with it. One
#                 from Apple will not do: its signatures name a team, not this certificate, and install.sh refuses them
#
# MACBAK_EDITION=<file> stands in for the default path in tests; release.sh refuses it.
EDITION=""
BUNDLE_ID=local.roomloop.native
APP_NAME=Macbak
UPDATE=sparkle
REPOSITORY=jaewooongyun/macbak
ISSUES=""
MANAGED_LIST=""
CERT=34627E82A5ACE2A75F3906068089D4FAE3CECAF4

# owner/name as GitHub allows it; "." and ".." would step out of an address built from it.
repository_ok() {
    local LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9-]+/([A-Za-z0-9._-]+)$ ]] && [ "${BASH_REMATCH[1]}" != . ] && [ "${BASH_REMATCH[1]}" != .. ]
}

# $1 key · $2 value · $3 the settings file's folder
edition_value_ok() {
    local LC_ALL=C
    case "$1" in
        # The public build's identifier would mix its settings, permissions and updates with this one's.
        BUNDLE_ID) [[ "$2" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] && [ "$2" != local.roomloop.native ] ;;
        APP_NAME) [[ "$2" =~ ^[A-Za-z0-9]([A-Za-z0-9\ -]*[A-Za-z0-9])?$ ]] ;;
        UPDATE) [ "$2" = gh ] ;;
        REPOSITORY | ISSUES) repository_ok "$2" ;;
        MANAGED_LIST) [[ "$2" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*\.json$ ]] && [ -f "$3/$2" ] ;;
        CERT) [[ "$2" =~ ^[0-9A-Fa-f]{40}$ ]] ;;
    esac
}

read_edition() {
    local file="$1" folder line key value seen=" "
    folder="$(dirname "$file")"
    [ -f "$file" ] && [ -r "$file" ] || { echo "edition: cannot read $file" >&2; return 1; }
    while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]] && continue
        key="${line%%=*}"
        value="${line#*=}"
        case "$key" in
            BUNDLE_ID | APP_NAME | UPDATE | REPOSITORY | ISSUES | MANAGED_LIST | CERT) ;;
            *) echo "edition: $file has a line that is not one of its keys: $key" >&2; return 1 ;;
        esac
        [ "$line" != "$key" ] || { echo "edition: $key has no value" >&2; return 1; }
        case "$seen" in *" $key "*) echo "edition: $key is written twice" >&2; return 1 ;; esac
        edition_value_ok "$key" "$value" "$folder" || { echo "edition: $key has a value it cannot take: $value" >&2; return 1; }
        printf -v "$key" '%s' "$value"
        seen="$seen$key "
    done < "$file"
    for key in BUNDLE_ID APP_NAME UPDATE REPOSITORY ISSUES MANAGED_LIST CERT; do
        case "$seen" in *" $key "*) ;; *) echo "edition: $file lacks $key" >&2; return 1 ;; esac
    done
    # As `security find-identity` prints it.
    CERT="$(tr 'a-f' 'A-F' <<<"$CERT")"
    MANAGED_LIST="$folder/$MANAGED_LIST"
    EDITION="$file"
}

EDITION_FILE="${MACBAK_EDITION:-$ROOT/edition/internal.env}"
# A named file, or a link to one that is gone, must be read: falling back to the public build would hide the mistake.
if [ -n "${MACBAK_EDITION:-}" ] || [ -e "$EDITION_FILE" ] || [ -L "$EDITION_FILE" ]; then
    read_edition "$EDITION_FILE" || exit 1
fi
