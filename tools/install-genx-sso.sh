#!/bin/bash
# GenX Contact Center single sign-on for the stock VICIdial pages (the GenX Switch V1 "login shim", ported).
# One sign-in opens the admin pages (no browser Basic-auth box) or the agent screen, and the one-link portal
# (DynPortal index.php) hands the password over, so nobody types it twice.
#
#   bash tools/install-genx-sso.sh install  [--portal-url <https url>] [--host <this box's fqdn>] [--web-root <dir>] [--fpm-conf <file>] [--dry-run]
#   bash tools/install-genx-sso.sh rollback [--web-root <dir>] [--fpm-conf <file>]
#   bash tools/install-genx-sso.sh check    [--host <fqdn>] [--web-root <dir>] [--fpm-conf <file>]      read-only
#
# Run it on every VICIdial web box people sign in on (admin box, agent web boxes; not on the agent LB).
# install: copies genx-sso/glogin.php + gprepend.php to <web root>/vicidial/ (root:root 0644), adds ONE line to the
#   php-fpm pool (php_admin_value[auto_prepend_file] = <web root>/vicidial/gprepend.php), writes /etc/genx/portal-url
#   when --portal-url is given (the sign-in portal: agent "log in again" goes there, and its hand-off POST is
#   accepted), then php-fpm configtest + reload and a smoke test (glogin.php 200, admin.php 302 for a browser,
#   still 401 for a client without Accept: text/html). Any failure restores the pool file and reloads.
#   Clients that send their own Basic credentials (API, scripts) keep working unchanged.
# rollback: removes the pool line, reloads php-fpm, removes the two files and /etc/genx/portal-url. Stock Basic auth
#   is back at once.
# Refuses when another auto_prepend_file is configured (php-fpm pool, php.ini, .user.ini of the GenX overlay).
# Exit 0 = done, 1 = error (nothing left half installed), 2 = usage.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
SRC="$HERE/../genx-sso"
WEB_ROOT=/var/www/html
FPM_CONF=/etc/php-fpm.d/www.conf
PORTAL_FILE=/etc/genx/portal-url
PORTAL_URL=""
HOST=""
DRY_RUN=0
CMD="${1:-}"; [ $# -gt 0 ] && shift

usage() { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
die() { echo "ERROR: $*" >&2; exit 1; }
run() { if [ "$DRY_RUN" = 1 ]; then echo "DRY-RUN: $*" >&2; else "$@"; fi; }
valid_portal_url() { [[ "$1" =~ ^https://[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(:[0-9]{1,5})?(/[A-Za-z0-9._~/%-]*)?$ ]]; }

while [ $# -gt 0 ]; do
    case "$1" in
        --portal-url) PORTAL_URL="${2:-}"; shift 2 ;;
        --host) HOST="${2:-}"; shift 2 ;;
        --web-root) WEB_ROOT="${2:-}"; shift 2 ;;
        --fpm-conf) FPM_CONF="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage ;;
        *) echo "ERROR: unknown option $1" >&2; usage ;;
    esac
done
[ -z "$HOST" ] || [[ "$HOST" =~ ^[A-Za-z0-9.-]+$ ]] || die "--host must be a hostname"
[[ "$WEB_ROOT" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "--web-root must be a plain absolute path"
[ -z "$PORTAL_URL" ] || valid_portal_url "$PORTAL_URL" || die "--portal-url must be a plain https:// URL (e.g. https://login.example.com/)"

VDIR="$WEB_ROOT/vicidial"
LINE="php_admin_value[auto_prepend_file] = $VDIR/gprepend.php"

# Any other auto_prepend_file would either lose against ours or replace it: refuse instead of guessing.
other_prepend() {
    local o
    o="$(grep -R -h -E '^[[:space:]]*(php_admin_value|php_value)\[auto_prepend_file\][[:space:]]*=[[:space:]]*[^[:space:]]' /etc/php-fpm.conf /etc/php-fpm.d "$FPM_CONF" 2>/dev/null | grep -v -F "$VDIR/gprepend.php" | head -1 || true)"
    [ -z "$o" ] || { echo "php-fpm: $o"; return 0; }
    o="$(grep -R -l -E '^[[:space:]]*auto_prepend_file[[:space:]]*=[[:space:]]*[^[:space:]]' /etc/php.ini /etc/php.d 2>/dev/null | head -1 || true)"
    [ -z "$o" ] || { echo "php.ini: $o"; return 0; }
    o="$(grep -l -E '^[[:space:]]*auto_prepend_file[[:space:]]*=[[:space:]]*[^[:space:]]' "$VDIR/.user.ini" "$WEB_ROOT/agc/.user.ini" 2>/dev/null | head -1 || true)"
    [ -z "$o" ] || { echo ".user.ini: $o"; return 0; }
    return 1
}

code() { curl -sk -o /dev/null -w '%{http_code}' --max-time 8 "$@" 2>/dev/null || true; }
# smoke: 0 = the shim answers as designed on this box (through Apache on 127.0.0.1:443).
smoke() {
    local host c1 c2 c3 rc=0
    host="${HOST:-$(hostname -f 2>/dev/null || hostname)}"
    c1="$(code -H "Host: $host" https://127.0.0.1/vicidial/glogin.php)"
    c2="$(code -H "Host: $host" -H 'Accept: text/html' https://127.0.0.1/vicidial/admin.php)"
    c3="$(code -H "Host: $host" https://127.0.0.1/vicidial/admin.php)"
    # With a portal URL the sign-in page itself sends every GET to the portal (302); without one it is the form (200).
    local w1=200; [ -s "$PORTAL_FILE" ] && w1=302
    echo "glogin.php                    $c1 (want $w1)"; [ "$c1" = "$w1" ] || rc=1
    echo "admin.php, browser, no session $c2 (want 302 to glogin.php)"; [ "$c2" = 302 ] || rc=1
    echo "admin.php, no Accept header    $c3 (want 401: stock Basic auth for API clients/scripts)"; [ "$c3" = 401 ] || rc=1
    return "$rc"
}

do_install() {
    [ "$DRY_RUN" = 1 ] || [ "$(id -u)" = 0 ] || die "run as root (or --dry-run)"
    [ -f "$SRC/glogin.php" ] && [ -f "$SRC/gprepend.php" ] || die "missing $SRC/glogin.php or gprepend.php"
    [ -f "$VDIR/admin.php" ] && [ -f "$VDIR/functions.php" ] && [ -f "$VDIR/dbconnect_mysqli.php" ] || die "$VDIR is not a VICIdial web directory (admin.php, functions.php, dbconnect_mysqli.php)"
    [ -f "$FPM_CONF" ] || die "php-fpm pool file $FPM_CONF not found (--fpm-conf)"
    grep -q 'HCI' "$VDIR/functions.php" || die "$VDIR/functions.php has no user_authorization option 'HCI' (VICIdial too old for this sign-in)"
    local o
    if o="$(other_prepend)"; then die "another auto_prepend_file is configured ($o); the single sign-on cannot share it"; fi
    if command -v php >/dev/null 2>&1; then
        php -l "$SRC/glogin.php" >/dev/null || die "glogin.php does not parse"
        php -l "$SRC/gprepend.php" >/dev/null || die "gprepend.php does not parse"
        php -r 'exit(function_exists("openssl_encrypt") ? 0 : 1);' || die "PHP has no openssl extension"
    fi
    if [ "$DRY_RUN" = 1 ]; then
        echo "DRY-RUN: install glogin.php + gprepend.php into $VDIR (root:root 0644)"
        grep -q -F -x "$LINE" "$FPM_CONF" && echo "DRY-RUN: pool line already present" || echo "DRY-RUN: append to $FPM_CONF: $LINE"
        [ -z "$PORTAL_URL" ] || echo "DRY-RUN: write $PORTAL_FILE = $PORTAL_URL"
        echo "DRY-RUN: php-fpm -t, reload php-fpm, smoke test"
        return 0
    fi
    local ts bk
    ts="$(date -u +%Y%m%dT%H%M%SZ)"; bk="$FPM_CONF.pre-genx-sso-$ts"
    install -o root -g root -m 0644 "$SRC/glogin.php" "$SRC/gprepend.php" "$VDIR/"
    if [ -n "$PORTAL_URL" ]; then
        install -d -m 0755 "$(dirname "$PORTAL_FILE")"
        printf '%s\n' "$PORTAL_URL" > "$PORTAL_FILE"; chmod 0644 "$PORTAL_FILE"
        echo "wrote: $PORTAL_FILE = $PORTAL_URL"
    fi
    if grep -q -F -x "$LINE" "$FPM_CONF"; then
        echo "unchanged: $FPM_CONF (pool line present)"
    else
        cp -p "$FPM_CONF" "$bk"
        printf '\n; GenX single sign-on (tools/install-genx-sso.sh; "rollback" removes this line)\n%s\n' "$LINE" >> "$FPM_CONF"
        echo "wrote: $FPM_CONF (backup $bk)"
    fi
    undo() {
        echo "ERROR: $1; restoring $FPM_CONF" >&2
        if [ -f "$bk" ]; then cp -p "$bk" "$FPM_CONF"; else remove_line; fi
        rm -f "$VDIR/glogin.php" "$VDIR/gprepend.php"
        systemctl reload php-fpm || systemctl restart php-fpm || true
        exit 1
    }
    php-fpm -t >/dev/null 2>&1 || undo "php-fpm -t failed"
    systemctl reload php-fpm || undo "php-fpm reload failed"
    sleep 2
    smoke || undo "smoke test failed"
    echo "Single sign-on installed. Sign-in page: https://<this host>/vicidial/glogin.php (agents: ?agent=1)."
}

remove_line() {
    [ -f "$FPM_CONF" ] || return 0
    local tmp; tmp="$(mktemp)"
    grep -v -F -x "$LINE" "$FPM_CONF" | grep -v -F '; GenX single sign-on (tools/install-genx-sso.sh;' > "$tmp" || true
    cat "$tmp" > "$FPM_CONF"; rm -f "$tmp"
}

do_rollback() {
    [ "$(id -u)" = 0 ] || die "run as root"
    if [ -f "$FPM_CONF" ] && grep -q -F -x "$LINE" "$FPM_CONF"; then
        cp -p "$FPM_CONF" "$FPM_CONF.pre-genx-sso-rollback-$(date -u +%Y%m%dT%H%M%SZ)"
        remove_line
        php-fpm -t >/dev/null 2>&1 || die "php-fpm -t failed after removing the line; check $FPM_CONF"
        systemctl reload php-fpm
        echo "removed the pool line and reloaded php-fpm"
    fi
    rm -f "$VDIR/glogin.php" "$VDIR/gprepend.php" "$PORTAL_FILE"
    echo "Single sign-on removed: stock Basic auth on /vicidial/, stock agent sign-in on /agc/vicidial.php."
}

do_check() {
    local o
    printf 'files       %s\n' "$( [ -f "$VDIR/glogin.php" ] && [ -f "$VDIR/gprepend.php" ] && echo present || echo missing )"
    printf 'pool line   %s\n' "$( grep -q -F -x "$LINE" "$FPM_CONF" 2>/dev/null && echo present || echo missing )"
    printf 'portal url  %s\n' "$( cat "$PORTAL_FILE" 2>/dev/null || echo none )"
    if o="$(other_prepend)"; then echo "CONFLICT    $o"; fi
    smoke || true
}

case "$CMD" in
    install) do_install ;;
    rollback) do_rollback ;;
    check) do_check ;;
    *) usage ;;
esac
