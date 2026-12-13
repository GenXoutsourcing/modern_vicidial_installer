#!/bin/bash
# One-link sign-in on the agent LB. Unknown IPs that open https://<login fqdn>/ (or any https://<lb fqdn>/ page)
# get the GenX Contact Center sign-in portal; after a good sign-in the VB-firewall cron whitelists the IP and the
# same URL reaches the real agent boxes. With the single sign-on on the web boxes (tools/install-genx-sso.sh) and
# --agent-url/--admin-url pointing at their /vicidial/glogin.php, the password is typed once: see README.md
# "One-link sign-in and single sign-on".
#
#   bash tools/install-lb-portal.sh portal   --fqdn <lb fqdn> --agent-url <url> --admin-url <url> [--dry-run]
#   bash tools/install-lb-portal.sh firewall [--dry-run]        firewalld: non-whitelisted 443 -> 446 (permanent)
#   bash tools/install-lb-portal.sh check    --fqdn <lb fqdn> [--login-fqdn <fqdn>]   read-only
#   bash tools/install-lb-portal.sh rollback-firewall           undo `firewall`
#   bash tools/install-lb-portal.sh rollback-portal             stop, disable and mask httpd (packages stay)
#
# portal: the LB is a role-installer Web box (Apache, PHP-FPM, php-mysqlnd and the DynPortal already installed; no
#   packages are installed here). Apache is moved to 127.0.0.1:8446 only (HAProxy keeps 80/443/446) and unmasked
#   if a previous LB conversion masked it; every conf.d file with a Listen or SSLEngine line (ssl.conf,
#   viciportal-ssl.conf) plus welcome/autoindex/userdir is parked as *.genx-lb-off. The DynPortal is re-installed from
#   assets/dynportal.zip + dynportal-genx/{index,signin}.php (tools/install-dynportal.sh, also the fail2ban genx-portal
#   jail), inc/genx-signin.inc.php = hand-off targets + LB host + probe path, $PORTAL_redirecturl/-admin in
#   inc/defaults.inc.php, mod_remoteip trusting X-Forwarded-For from 127.0.0.1 only (/etc/httpd/conf.d/genx-remoteip.conf,
#   the name signin.php reads), /etc/astguiclient.conf readable by group apache (the DB login VB-firewall already uses).
#   Then re-render HAProxy: install-agent-lb.sh ... --skip-certbot --local-portal [--login-fqdn <fqdn>].
# firewall: new permanent zone genxwl = sources ipset:dynamiclist, ipset:whitenets and every address that zone public
#   accepts by `source address` rich rule; it carries https, 446/tcp, "whiteips accept" and a copy of every public rich
#   rule. Zone public (everyone else) gets forward-port 443 -> 446: they reach the portal on https://<lb fqdn>/.
#   ipset:whiteips stays in zone trusted. Source zones are matched before interface zones, so whitelisted traffic never
#   sees the redirect. 446/tcp must be open in zone public (it is the portal's own port): added if missing.
# Backups: /root/genx-lb-portal-backup/<UTC ts>/ (firewalld dir, httpd.conf, haproxy.cfg, conf.d, astguiclient.conf mode).
# Exit 0 = done, 1 = error, 2 = usage.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ZIP="${GENX_DYNPORTAL_ZIP:-$HERE/../assets/dynportal.zip}"
ROOT=/var/www/vhosts/dynportal
ZONE=genxwl
PORT=8446
PROBE_PATH=/genx-signin-probe.svg
BK=/root/genx-lb-portal-backup/$(date -u +%Y%m%dT%H%M%SZ)
CMD="${1:-}"; [ $# -gt 0 ] && shift
FQDN=""; LOGIN_FQDN=""; AGENT_URL=""; ADMIN_URL=""; DRY_RUN=0

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
die() { echo "ERROR: $*" >&2; exit 1; }
run() { if [ "$DRY_RUN" = 1 ]; then echo "DRY-RUN: $*" >&2; else "$@"; fi; }
# firewall-cmd --reload empties the RUNTIME entries of the whitelist ipsets (VB-firewall fills them at runtime only), so
# until its next cron run whitelisted users would be treated as strangers. Refill at once with the same VB-firewall
# command lines root's crontab uses (each distinct one once); without a crontab entry, the stock call.
refill_whitelist() {
    local vb=/usr/bin/VB-firewall cmds c n=0
    [ -x "$vb" ] || { echo "NOTE: $vb not found: the whitelist ipsets are not refilled here."; return 0; }
    cmds="$(crontab -l 2>/dev/null | grep -v '^[[:space:]]*#' | grep -o "$vb[^;|&>]*" | sed 's/[[:space:]]*$//' | sort -u)"
    [ -n "$cmds" ] || cmds="$vb --white --dynamic --quiet"
    while IFS= read -r c; do
        [ -n "$c" ] || continue
        # shellcheck disable=SC2086  # a crontab command line: word splitting is intended
        if run $c; then n=$((n+1)); else echo "WARNING: failed: $c (the cron job will retry within a minute)"; fi
    done <<< "$cmds"
    [ "$DRY_RUN" = 1 ] || echo "whitelist ipsets refilled after the reload ($n VB-firewall run(s))."
}
valid_fqdn() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]; }
valid_url() { [[ "$1" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/[A-Za-z0-9._/-]*(\?[A-Za-z0-9=\&_-]*)?$ ]]; }

while [ $# -gt 0 ]; do
    case "$1" in
        --fqdn) FQDN="${2:-}"; shift 2 ;;
        --login-fqdn) LOGIN_FQDN="${2:-}"; shift 2 ;;
        --agent-url) AGENT_URL="${2:-}"; shift 2 ;;
        --admin-url) ADMIN_URL="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage ;;
        *) echo "ERROR: unknown option $1" >&2; usage ;;
    esac
done

backup() {
    [ "$DRY_RUN" = 1 ] && { echo "DRY-RUN: back up to $BK"; return 0; }
    install -d -m 700 "$BK"
    [ -d /etc/firewalld ] && cp -a /etc/firewalld "$BK/firewalld"
    [ -d /etc/httpd/conf.d ] && cp -a /etc/httpd/conf.d "$BK/httpd-conf.d"
    [ -f /etc/httpd/conf/httpd.conf ] && cp -p /etc/httpd/conf/httpd.conf "$BK/httpd.conf"
    [ -f /etc/haproxy/haproxy.cfg ] && cp -p /etc/haproxy/haproxy.cfg "$BK/haproxy.cfg"
    [ -f /etc/astguiclient.conf ] && stat -c '%U:%G %a' /etc/astguiclient.conf > "$BK/astguiclient.conf.mode"
    echo "backup: $BK"
    return 0
}

do_portal() {
    [ -n "$FQDN" ] && valid_fqdn "$FQDN" || die "--fqdn <lb fqdn> is required"
    valid_url "$AGENT_URL" || die "--agent-url must be a plain https:// URL (where agents sign in, e.g. https://<lb fqdn>/vicidial/glogin.php?agent=1)"
    valid_url "$ADMIN_URL" || die "--admin-url must be a plain https:// URL (where admins sign in, e.g. https://<admin fqdn>/vicidial/glogin.php)"
    [ "$DRY_RUN" = 1 ] || [ "$(id -u)" = 0 ] || die "run as root (or --dry-run)"
    [ -f "$ZIP" ] || die "missing $ZIP"
    [ -f /etc/astguiclient.conf ] || die "/etc/astguiclient.conf missing (the portal uses VB-firewall's DB login)"
    local p
    # This box was built by the role installer (Web role): the web stack is there, only reconfigured here.
    for p in httpd php-fpm php-mysqlnd php-cli; do
        rpm -q "$p" >/dev/null 2>&1 || die "$p is not installed: run this on a role-installed Web box (this tool installs no PHP)"
    done
    # PHP2Shell gate, same as the installers (read-only).
    bash "$HERE/ensure-patched-php.sh" --check || die "PHP is not on a patched 8.2 build: bash tools/ensure-patched-php.sh --upgrade first"
    backup
    # Only for pass_hash_enabled=1 (portal bcrypt helper); a missing package only warns.
    rpm -q perl-Crypt-Eksblowfish >/dev/null 2>&1 || run dnf -y install perl-Crypt-Eksblowfish || echo "WARNING: perl-Crypt-Eksblowfish not installed (only needed with password hashing on)"
    if command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled; then
        run semanage port -a -t http_port_t -p tcp "$PORT" 2>/dev/null || run semanage port -m -t http_port_t -p tcp "$PORT"
    fi
    # A previous LB conversion masks httpd; the portal needs it.
    run systemctl unmask httpd
    # Apache listens on loopback only: HAProxy owns 80/443/446 on this box. Anything that would bind or answer is parked.
    if [ "$DRY_RUN" = 1 ]; then echo "DRY-RUN: httpd.conf Listen -> 127.0.0.1:$PORT; park conf.d files with Listen/SSLEngine + welcome/autoindex/userdir"
    else
        sed -i -E "s/^Listen .*/Listen 127.0.0.1:$PORT/" /etc/httpd/conf/httpd.conf
        grep -q "^Listen 127.0.0.1:$PORT$" /etc/httpd/conf/httpd.conf || die "could not set Listen in httpd.conf"
        local f
        for f in /etc/httpd/conf.d/*.conf; do
            [ -f "$f" ] || continue
            case "$(basename "$f")" in genx-remoteip.conf|genx-lb-portal.conf|genx-servertokens.conf) continue ;; esac
            if grep -qE '^[[:space:]]*(Listen|SSLEngine)[[:space:]]' "$f" \
                || case "$(basename "$f")" in welcome.conf|autoindex.conf|userdir.conf) true ;; *) false ;; esac; then
                echo "parking $f"
                mv -f "$f" "$f.genx-lb-off"
            fi
        done
        cat > /etc/httpd/conf.d/genx-remoteip.conf <<'EOF'
# GenX LB portal: HAProxy (127.0.0.1) is the only proxy whose X-Forwarded-For is trusted.
<IfModule !remoteip_module>
    LoadModule remoteip_module modules/mod_remoteip.so
</IfModule>
RemoteIPHeader X-Forwarded-For
RemoteIPInternalProxy 127.0.0.1
EOF
        cat > /etc/httpd/conf.d/genx-lb-portal.conf <<EOF
# GenX one-link sign-in on the agent LB (tools/install-lb-portal.sh). Plain HTTP on loopback; HAProxy
# fe_dynportal terminates TLS on 446 (and on 443 for non-whitelisted IPs, firewalld forward-port).
ServerName $FQDN
<VirtualHost 127.0.0.1:$PORT>
    ServerName $FQDN
    DocumentRoot "$ROOT"
    DirectoryIndex index.php valid8.php
    ErrorLog "/var/log/httpd/dynportal.error_log"
    CustomLog "/var/log/httpd/dynportal.access_log" "%a %t \"%r\" %>s %b"
    <IfModule mod_ssl.c>
        SSLEngine off
    </IfModule>
    <Directory "$ROOT">
        Options -Indexes -FollowSymLinks
        AllowOverride None
        Require all granted
    </Directory>
    <LocationMatch "^/(?!(?:index\.php|signin\.php|valid8\.php|css/[A-Za-z0-9._-]+\.css|images/[A-Za-z0-9._-]+\.(?:png|svg))?$)">
        Require all denied
    </LocationMatch>
    <IfModule mod_headers.c>
        Header always unset X-Powered-By
        Header always set X-Content-Type-Options nosniff
    </IfModule>
</VirtualHost>
EOF
        chmod 0644 /etc/httpd/conf.d/genx-remoteip.conf /etc/httpd/conf.d/genx-lb-portal.conf
    fi
    run bash "$HERE/install-dynportal.sh" "$ZIP" "$ROOT"
    if [ "$DRY_RUN" = 1 ]; then echo "DRY-RUN: write $ROOT/inc/genx-signin.inc.php (agent $AGENT_URL, admin $ADMIN_URL, LB host $FQDN, probe $PROBE_PATH); set \$PORTAL_redirecturl/-admin in inc/defaults.inc.php"
    else
        cat > "$ROOT/inc/genx-signin.inc.php" <<EOF
<?php
// One-link sign-in targets on the agent LB (tools/install-lb-portal.sh).
\$GENX_SIGNIN_AGENT_URL='$AGENT_URL';
\$GENX_SIGNIN_ADMIN_URL='$ADMIN_URL';
\$GENX_SIGNIN_LB_HOST='$FQDN';
\$GENX_SIGNIN_PROBE_PATH='$PROBE_PATH';
EOF
        chmod 0644 "$ROOT/inc/genx-signin.inc.php"
        php -l "$ROOT/inc/genx-signin.inc.php" >/dev/null
        # install-dynportal.sh unpacked a fresh defaults.inc.php: point the stock redirect at the same targets.
        if [ -f "$ROOT/inc/defaults.inc.php" ]; then
            sed -i -E "s|^\\\$PORTAL_redirecturl=.*|\$PORTAL_redirecturl='${AGENT_URL//&/\\&}';|; s|^\\\$PORTAL_redirectadmin=.*|\$PORTAL_redirectadmin='${ADMIN_URL//&/\\&}';|" "$ROOT/inc/defaults.inc.php"
            php -l "$ROOT/inc/defaults.inc.php" >/dev/null
        fi
    fi
    run chgrp apache /etc/astguiclient.conf
    run chmod 0640 /etc/astguiclient.conf
    if [ "$DRY_RUN" = 0 ]; then apachectl configtest || die "apachectl configtest failed (backup in $BK)"; fi
    run systemctl enable --now php-fpm
    run systemctl enable httpd
    # restart, not reload: the Listen address changed.
    run systemctl restart httpd
    echo "Portal on 127.0.0.1:$PORT. Next: install-agent-lb.sh --fqdn $FQDN --agent ... --skip-certbot --local-portal [--login-fqdn <fqdn>], then check, then firewall."
}

do_firewall() {
    [ "$DRY_RUN" = 1 ] || [ "$(id -u)" = 0 ] || die "run as root (or --dry-run)"
    local fc=(firewall-cmd --permanent) s cur r a
    systemctl is-active -q firewalld || die "firewalld is not running"
    backup
    if ! "${fc[@]}" --get-zones | tr ' ' '\n' | grep -qx "$ZONE"; then run "${fc[@]}" --new-zone="$ZONE" >/dev/null; fi
    for s in ipset:dynamiclist ipset:whitenets $("${fc[@]}" --zone=public --list-rich-rules | sed -n 's/^rule family="ipv4" source address="\([0-9./]*\)" accept$/\1/p'); do
        cur=$("${fc[@]}" --get-zone-of-source="$s" 2>/dev/null || true)
        if [ -n "$cur" ] && [ "$cur" != "no zone" ] && [ "$cur" != "$ZONE" ]; then
            echo "moving source $s from zone $cur to $ZONE"
            run "${fc[@]}" --zone="$cur" --remove-source="$s" >/dev/null
        fi
        "${fc[@]}" --zone="$ZONE" --query-source="$s" >/dev/null 2>&1 || run "${fc[@]}" --zone="$ZONE" --add-source="$s" >/dev/null
    done
    "${fc[@]}" --zone="$ZONE" --query-service=https >/dev/null 2>&1 || run "${fc[@]}" --zone="$ZONE" --add-service=https >/dev/null
    "${fc[@]}" --zone="$ZONE" --query-port=446/tcp >/dev/null 2>&1 || run "${fc[@]}" --zone="$ZONE" --add-port=446/tcp >/dev/null
    r='rule family="ipv4" source ipset="whiteips" accept'
    "${fc[@]}" --zone="$ZONE" --query-rich-rule="$r" >/dev/null 2>&1 || run "${fc[@]}" --zone="$ZONE" --add-rich-rule="$r" >/dev/null
    while IFS= read -r a; do
        [ -n "$a" ] || continue
        "${fc[@]}" --zone="$ZONE" --query-rich-rule="$a" >/dev/null 2>&1 || run "${fc[@]}" --zone="$ZONE" --add-rich-rule="$a" >/dev/null
    done < <("${fc[@]}" --zone=public --list-rich-rules)
    # The redirected packets are filtered as 446: zone public must accept it (the portal's own port).
    if ! "${fc[@]}" --zone=public --query-port=446/tcp >/dev/null 2>&1 && ! "${fc[@]}" --zone=public --query-service=Dynportal >/dev/null 2>&1; then
        echo "zone public did not accept 446/tcp: adding it (the portal's port)"
        run "${fc[@]}" --zone=public --add-port=446/tcp >/dev/null
    fi
    r='port=443:proto=tcp:toport=446'
    "${fc[@]}" --zone=public --query-forward-port="$r" >/dev/null 2>&1 || run "${fc[@]}" --zone=public --add-forward-port="$r" >/dev/null
    run firewall-cmd --reload >/dev/null
    refill_whitelist
    echo "firewall: zone $ZONE (whitelisted) keeps 443; zone public: 443 -> 446 (portal)."
}

do_rollback_firewall() {
    [ "$(id -u)" = 0 ] || die "run as root"
    local fc=(firewall-cmd --permanent) s
    backup
    "${fc[@]}" --zone=public --remove-forward-port='port=443:proto=tcp:toport=446' >/dev/null 2>&1 || true
    if "${fc[@]}" --get-zones | tr ' ' '\n' | grep -qx "$ZONE"; then
        for s in $("${fc[@]}" --zone="$ZONE" --list-sources); do "${fc[@]}" --zone="$ZONE" --remove-source="$s" >/dev/null; done
        "${fc[@]}" --delete-zone="$ZONE" >/dev/null
    fi
    firewall-cmd --reload >/dev/null
    refill_whitelist
    echo "firewall rolled back: no 443 redirect; dynamiclist/whitenets/mgmt reach 443 through zone public's rich rules again."
}

do_rollback_portal() {
    [ "$(id -u)" = 0 ] || die "run as root"
    systemctl disable --now httpd php-fpm 2>/dev/null || true
    systemctl mask httpd
    echo "httpd stopped, disabled and masked (php-fpm stopped). Re-render HAProxy without --local-portal (or restore its backup) so 446 302s to the agents again."
}

do_check() {
    [ -n "$FQDN" ] && valid_fqdn "$FQDN" || die "--fqdn <lb fqdn> is required"
    local s
    for s in haproxy httpd php-fpm firewalld; do printf '%-9s %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null || true)"; done
    c() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" || true; }
    echo "loopback /            $(c -H "Host: $FQDN" "http://127.0.0.1:$PORT/") (want 200)"
    echo "loopback /inc/        $(c -H "Host: $FQDN" "http://127.0.0.1:$PORT/inc/defaults.inc.php") (want 403)"
    if [ -n "$LOGIN_FQDN" ]; then
        # With a login name the portal answers on that name only; the LB name on 446 is closed (000) except the probe.
        echo "446 / (LB name)       $(c --resolve "$FQDN:446:127.0.0.1" "https://$FQDN:446/") (want 000: closed)"
        echo "446 / (login name)    $(c --resolve "$LOGIN_FQDN:446:127.0.0.1" "https://$LOGIN_FQDN:446/") (want 200)"
        echo "446 other path        $(c --resolve "$LOGIN_FQDN:446:127.0.0.1" "https://$LOGIN_FQDN:446/vicidial/admin.php") (want 302)"
    else
        echo "446 /                 $(c --resolve "$FQDN:446:127.0.0.1" "https://$FQDN:446/") (want 200)"
        echo "446 other path        $(c --resolve "$FQDN:446:127.0.0.1" "https://$FQDN:446/vicidial/admin.php") (want 302)"
    fi
    echo "446 probe             $(c --resolve "$FQDN:446:127.0.0.1" "https://$FQDN:446$PROBE_PATH") (want 404)"
    echo "443 probe (agents)    $(c --resolve "$FQDN:443:127.0.0.1" "https://$FQDN$PROBE_PATH") (want 200)"
    if [ -n "$LOGIN_FQDN" ]; then
        echo "443 login /           $(c --resolve "$LOGIN_FQDN:443:127.0.0.1" "https://$LOGIN_FQDN/") (want 200)"
        echo "443 login probe       $(c --resolve "$LOGIN_FQDN:443:127.0.0.1" "https://$LOGIN_FQDN$PROBE_PATH") (want 404)"
        echo "443 login other path  $(c --resolve "$LOGIN_FQDN:443:127.0.0.1" "https://$LOGIN_FQDN/agc/vicidial.php") (want 302)"
    fi
    echo "zone $ZONE sources:   $(firewall-cmd --permanent --zone="$ZONE" --list-sources 2>/dev/null || echo none)"
    echo "public forward-ports: $(firewall-cmd --permanent --zone=public --list-forward-ports 2>/dev/null)"
}

case "$CMD" in
    portal) do_portal ;;
    firewall) do_firewall ;;
    check) do_check ;;
    rollback-firewall) do_rollback_firewall ;;
    rollback-portal) do_rollback_portal ;;
    *) usage ;;
esac
