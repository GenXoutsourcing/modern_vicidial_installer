#!/bin/bash
# Build the GenX Contact Center agent load balancer (HAProxy) on an AlmaLinux 9 box, the shape the Quintessa agent LB
# has (a role-installer Web box converted to HAProxy by hand; this tool makes that repeatable).
#
#   bash tools/install-agent-lb.sh --fqdn <lb fqdn> --agent <ip>:<agent fqdn> [--agent <ip>:<agent fqdn> ...] \
#        (--email <le email> | --no-email | --skip-certbot) [--local-portal [--login-fqdn <sign-in fqdn>]] \
#        [--stop-httpd] [--sticky] [--dry-run]
#   bash tools/install-agent-lb.sh --render --fqdn ... --agent ...     print haproxy.cfg only (no root, changes nothing)
#
# What it builds:
#   :443  TLS for <lb fqdn>, re-encrypt to every agent :443 (SNI = agent fqdn), balance leastconn, 600 s timeouts
#         (agent long-polls), health check GET /agc/vicidial.php. X-Forwarded-For is added for every client
#         (the agent web boxes trust this LB's private IP: role installer GENX_LB_PRIVATE_IP).
#   :80   /.well-known/acme-challenge/ -> certbot standalone 127.0.0.1:8888, everything else 301 to https.
#   :446  DynPortal is not proxied: 302 to <agent 1 fqdn>:446 while agent 1's /valid8.php answers, else to agent 2.
#         --local-portal (one-link sign-in): :446 serves the LB's own portal instead (Apache on 127.0.0.1:8446,
#         built by tools/install-lb-portal.sh), Connection: close on every answer (so the firewalld 443->446 redirect
#         is decided afresh per connection once the IP is whitelisted), /genx-signin-probe.svg = 404 here (the
#         sign-in page's access probe must fail until the real agent boxes answer it on 443; fe_https answers it 200),
#         any other non-portal path = 302 to /.
#         --login-fqdn: on :443 too, Host <sign-in fqdn> (any case, port ignored) is served by that portal with the
#         same path rules, so whitelisted IPs also get the sign-in page there (one link for everyone); every other
#         Host on :443 still goes to the agent boxes unchanged.
#   cert  Let's Encrypt (standalone, http-01 port 8888) for <lb fqdn> (+ <sign-in fqdn> with --login-fqdn);
#         HAProxy reads /etc/ssl/<fqdn>/<fqdn>.pem (fullchain + privkey, 600). Renewal = stock certbot-renew.timer
#         plus hooks:
#           pre/genx-acme-open.sh    open 80/tcp at RUNTIME only (firewalld), remember it in /run
#           post/genx-acme-close.sh  close it again (a reboot or firewalld reload also closes it: fails closed)
#           deploy/haproxy-pem.sh    rebuild the combined pem, haproxy -c, reload
#         The hand-made Quintessa hooks (pre/open-acme-port, post/close-acme-port, deploy/haproxy-combine) are moved
#         aside (*.replaced-by-genx) so port 80 is not handled twice.
#   --sticky  pin a browser to one agent box (cookie GXLB). Only needed when admins sign in through the LB name with the
#         single sign-on (tools/install-genx-sso.sh): its session lives on one box. Agents do not need it.
#   --stop-httpd  the role installer leaves Apache on 80/443/446: stop, disable and MASK it so HAProxy can bind
#         (not with --local-portal: there Apache stays, on 127.0.0.1:8446 only, see tools/install-lb-portal.sh).
#
# The agent web boxes need GENX_LB_PRIVATE_IP=<this LB's private IP> in the role installer (mod_remoteip) so Apache
# logs the agent's real IP. This tool does not touch firewalld permanently, the VB-firewall cron or the reboot cron:
# 443/446 reach the LB through the VB-firewall ipsets like on every other box (one-link sign-in firewall step:
# tools/install-lb-portal.sh firewall).
#
# Idempotent: re-running re-renders the config, keeps the existing cert (certbot only runs when no cert exists
# for <lb fqdn>, or when --login-fqdn is new to it), backs up a changed haproxy.cfg as
# haproxy.cfg.pre-genx-lb-<UTC ts> and reloads.
# Exit 0 = LB built (or --render printed), 1 = error (haproxy.cfg left as it was), 2 = usage.

set -euo pipefail

FQDN=""
AGENTS=()
EMAIL=""
NO_EMAIL=0
SKIP_CERTBOT=0
DRY_RUN=0
RENDER=0
LOCAL_PORTAL=0
STOP_HTTPD=0
STICKY=0
LOGIN_FQDN=""
HAPROXY_CFG="${HAPROXY_CFG:-/etc/haproxy/haproxy.cfg}"
LE_DIR="${LE_DIR:-/etc/letsencrypt}"
HOOK_DIR="$LE_DIR/renewal-hooks"
ACME_FLAG=/run/genx-acme-port80
# The access probe the sign-in page loads on the LB host: HAProxy answers it itself on 443 (never on the portal).
PROBE_PATH=/genx-signin-probe.svg

usage() {
    sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
}

die() { echo "ERROR: $*" >&2; exit 1; }

valid_fqdn() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]; }
valid_ipv4() {
    local o
    [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    for o in ${1//./ }; do [ "$o" -le 255 ] || return 1; done
}

while [ $# -gt 0 ]; do
    case "$1" in
        --fqdn) FQDN="${2:-}"; shift 2 ;;
        --agent) AGENTS+=("${2:-}"); shift 2 ;;
        --email) EMAIL="${2:-}"; shift 2 ;;
        --no-email) NO_EMAIL=1; shift ;;
        --skip-certbot) SKIP_CERTBOT=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --render) RENDER=1; shift ;;
        --local-portal) LOCAL_PORTAL=1; shift ;;
        --login-fqdn) LOGIN_FQDN="${2:-}"; shift 2 ;;
        --stop-httpd) STOP_HTTPD=1; shift ;;
        --sticky) STICKY=1; shift ;;
        -h|--help) usage ;;
        *) echo "ERROR: unknown option $1" >&2; usage ;;
    esac
done

[ -n "$FQDN" ] || { echo "ERROR: --fqdn is required" >&2; usage; }
valid_fqdn "$FQDN" || die "--fqdn '$FQDN' is not a hostname"
if [ -n "$LOGIN_FQDN" ]; then
    valid_fqdn "$LOGIN_FQDN" && [ "$LOGIN_FQDN" != "$FQDN" ] || die "--login-fqdn '$LOGIN_FQDN' must be a hostname other than --fqdn"
    [ "$LOCAL_PORTAL" = 1 ] || die "--login-fqdn needs --local-portal (it is the sign-in portal's name)"
fi
[ "$STOP_HTTPD" = 0 ] || [ "$LOCAL_PORTAL" = 0 ] || die "--stop-httpd and --local-portal exclude each other (the portal is Apache on 127.0.0.1:8446)"
[ "${#AGENTS[@]}" -ge 1 ] || { echo "ERROR: at least one --agent <ip>:<fqdn> is required" >&2; usage; }

AGENT_IP=()
AGENT_FQDN=()
for a in "${AGENTS[@]}"; do
    ip="${a%%:*}"; name="${a#*:}"
    [ "$ip" != "$a" ] || die "--agent '$a' must be <private ip>:<agent fqdn>"
    valid_ipv4 "$ip" || die "--agent '$a': '$ip' is not an IPv4 address"
    valid_fqdn "$name" || die "--agent '$a': '$name' is not a hostname"
    [ "$name" != "$FQDN" ] || die "--agent '$a': agent fqdn must differ from the LB fqdn (DynPortal redirects to it)"
    AGENT_IP+=("$ip"); AGENT_FQDN+=("$name")
done

PEM="/etc/ssl/$FQDN/$FQDN.pem"

render_head() {
    cat <<EOF
# GenX Contact Center agent LB for $FQDN, built by tools/install-agent-lb.sh. Do not edit by hand: re-run the tool.
# 443: TLS terminates here, re-encrypt over the private VLAN to the agent web boxes (leastconn).
# 80 : ACME -> certbot standalone 127.0.0.1:8888 (80/tcp opened at runtime by the certbot pre-hook only; renew via certbot-renew.timer + deploy hook).
# 446: $( [ "$LOCAL_PORTAL" = 1 ] && echo "the LB's own DynPortal sign-in (127.0.0.1:8446), also 443 for non-whitelisted IPs (firewalld forward-port)" || echo "DynPortal is not proxied: 302 to agent 1:446, agent 2:446 when agent 1's valid8.php is down.")
global
    log         127.0.0.1 local2
    chroot      /var/lib/haproxy
    maxconn     20000
    user        haproxy
    group       haproxy
    daemon
    stats socket /var/lib/haproxy/stats
    ssl-default-bind-options ssl-min-ver TLSv1.2
    tune.ssl.default-dh-param 2048

defaults
    mode                    http
    log                     global
    option                  httplog
    option                  dontlognull
    option                  forwardfor except 127.0.0.0/8
    option                  redispatch
    retries                 3
    timeout http-request    30s
    timeout queue           1m
    timeout connect         10s
    timeout client          600s
    timeout server          600s
    timeout http-keep-alive 10s
    timeout check           600s
    maxconn                 20000

frontend fe_http
    bind *:80
    acl acme path_beg /.well-known/acme-challenge/
    use_backend bk_acme if acme
    http-request redirect scheme https code 301 unless acme

backend bk_acme
    server certbot 127.0.0.1:8888
EOF
}

render_full() {
    local i n backup login_rule="" login_resp="" probe_rule="" login_use="" login_only=""
    if [ "$LOCAL_PORTAL" = 1 ]; then
        # The access probe: on 443 HAProxy answers it itself (200 image) for every Host but the login name, so the
        # sign-in page's <img> loads only once this IP is whitelisted and 443 reaches HAProxy. A non-whitelisted IP is
        # forwarded 443 -> 446 by firewalld and gets 404 from fe_dynportal.
        probe_rule=$(printf '%s\n' \
            '    # one-link sign-in: access probe for the sign-in page (404 on the portal side, see fe_dynportal)' \
            "    http-request return status 200 content-type image/svg+xml string \"<svg xmlns='http://www.w3.org/2000/svg' width='1' height='1'/>\" hdr Cache-Control no-store if { path $PROBE_PATH }")
        probe_rule=$'\n'"$probe_rule"
    fi
    if [ -n "$LOGIN_FQDN" ]; then
        # The sign-in name always shows the LB's portal, whitelisted or not (one link for everyone).
        # Same path rules as fe_dynportal: the access probe path = 404 (the probe targets the LB host, never this name),
        # other non-portal paths = 302 to /; XFO DENY. The agent boxes' host guard never sees this name.
        login_rule=$(printf '%s\n' '' \
            "    # one-link sign-in: Host $LOGIN_FQDN = the sign-in portal (bk_portal), for whitelisted IPs too" \
            "    acl login_host hdr(host),field(1,:) -i $LOGIN_FQDN" \
            '    acl login_page path / /index.php /signin.php /valid8.php' \
            '    acl login_asset path_reg ^/(css/[A-Za-z0-9._-]+\.css|images/[A-Za-z0-9._-]+\.(png|svg))$' \
            '    http-request set-var(txn.gx_login) bool(true) if login_host' \
            "    http-request return status 404 content-type text/plain string \"Not found\" if login_host { path $PROBE_PATH }" \
            '    http-request redirect location / code 302 if login_host !login_page !login_asset')
        login_rule=$'\n'"${login_rule#$'\n'}"
        login_use=$'\n    use_backend bk_portal if login_host'
        # With a login name, the portal answers on that name only: any other Host that lands on 446 (the LB name
        # from a non-whitelisted IP, forwarded 443 -> 446) gets its connection closed. The probe keeps its 404.
        login_only=$'\n'"    acl login_host hdr(host),field(1,:) -i $LOGIN_FQDN"$'\n''    http-request reject unless login_host'
        login_resp=$'\n    http-response set-header X-Frame-Options DENY if { var(txn.gx_login) -m bool }'
    fi
    render_head
    cat <<EOF

frontend fe_https
    bind *:443 ssl crt $PEM
    http-request set-header X-Forwarded-Proto https${login_rule}${probe_rule}${login_use}${login_resp}
    default_backend bk_agents

backend bk_agents
    balance leastconn
EOF
    [ "$STICKY" = 0 ] || echo '    cookie GXLB insert indirect nocache httponly secure attr "SameSite=Lax"'
    cat <<EOF
    option httpchk GET /agc/vicidial.php
    http-check expect status 200
EOF
    for i in "${!AGENT_IP[@]}"; do
        n=$((i + 1))
        echo "    server agent$n ${AGENT_IP[$i]}:443 ssl verify none sni str(${AGENT_FQDN[$i]}) check inter 5s fall 3 rise 2$( [ "$STICKY" = 0 ] || echo " cookie a$n" )"
    done
    if [ "$LOCAL_PORTAL" = 1 ]; then
        cat <<EOF

frontend fe_dynportal
    # One-link sign-in: the LB's own DynPortal (tools/install-lb-portal.sh). Non-whitelisted sources also land
    # here on 443 (firewalld forward-port 443->446). httpclose: a whitelisted IP's next connection
    # must be NATed afresh to the real 443.
    bind *:446 ssl crt $PEM
    option httpclose
    http-request set-header X-Forwarded-Proto https
    acl portal_page path / /index.php /signin.php /valid8.php
    acl portal_asset path_reg ^/(css/[A-Za-z0-9._-]+\\.css|images/[A-Za-z0-9._-]+\\.(png|svg))\$
    http-request return status 404 content-type text/plain string "Not found" if { path $PROBE_PATH }$login_only
    http-request redirect location / code 302 unless portal_page || portal_asset
    http-response set-header X-Frame-Options DENY
    default_backend bk_portal

backend bk_portal
    option httpchk GET /valid8.php
    http-check expect status 200
    server portal 127.0.0.1:8446 check inter 5s fall 2 rise 2
EOF
        return 0
    fi
    # DynPortal fallback: agent 2 when there is one, else agent 1 unconditionally.
    backup="${AGENT_FQDN[1]:-${AGENT_FQDN[0]}}"
    cat <<EOF

frontend fe_dynportal
    bind *:446 ssl crt $PEM
    redirect prefix https://${AGENT_FQDN[0]}:446 code 302 if { nbsrv(chk_valid8_agent1) gt 0 }
    redirect prefix https://$backup:446 code 302

backend chk_valid8_agent1
    option httpchk GET /valid8.php
    http-check expect status 200
    server agent1 ${AGENT_IP[0]}:446 ssl verify none sni str(${AGENT_FQDN[0]}) check inter 3s fall 2 rise 2
EOF
}

if [ "$RENDER" = 1 ]; then
    render_full
    exit 0
fi

[ "$DRY_RUN" = 1 ] || [ "$(id -u)" = 0 ] || die "run as root (or use --render / --dry-run)"
if [ "$SKIP_CERTBOT" = 0 ] && [ -z "$EMAIL" ] && [ "$NO_EMAIL" = 0 ]; then
    die "give --email <address> for Let's Encrypt, --no-email, or --skip-certbot (cert already at $PEM)"
fi

run() {
    if [ "$DRY_RUN" = 1 ]; then echo "DRY-RUN: $*"; else "$@"; fi
}

# write_file <path> <mode>: stdin -> path, only when the content changed.
write_file() {
    local path="$1" mode="$2" tmp
    tmp="$(mktemp)"
    cat > "$tmp"
    if [ -f "$path" ] && cmp -s "$tmp" "$path"; then
        rm -f "$tmp"; echo "unchanged: $path"; return 0
    fi
    if [ "$DRY_RUN" = 1 ]; then
        echo "DRY-RUN: would write $path ($mode):"; sed 's/^/    /' "$tmp"; rm -f "$tmp"; return 0
    fi
    install -d -m 755 "$(dirname "$path")"
    install -m "$mode" "$tmp" "$path"
    rm -f "$tmp"
    echo "wrote: $path"
}

# install_cfg <file>: validate a rendered config, back up the old one if it differs, install it, (re)start haproxy.
install_cfg() {
    local new="$1" ts
    if [ -f "$HAPROXY_CFG" ] && cmp -s "$new" "$HAPROXY_CFG"; then
        echo "unchanged: $HAPROXY_CFG"
    elif [ "$DRY_RUN" = 1 ]; then
        echo "DRY-RUN: would install $HAPROXY_CFG:"
        if [ -f "$HAPROXY_CFG" ]; then diff -u "$HAPROXY_CFG" "$new" || true; else sed 's/^/    /' "$new"; fi
        return 0
    else
        haproxy -c -q -f "$new" || die "rendered config failed haproxy -c; $HAPROXY_CFG left as it was"
        if [ -f "$HAPROXY_CFG" ]; then
            ts="$(date -u +%Y%m%dT%H%M%SZ)"
            cp -p "$HAPROXY_CFG" "$HAPROXY_CFG.pre-genx-lb-$ts"
            echo "backup: $HAPROXY_CFG.pre-genx-lb-$ts"
        fi
        install -m 644 "$new" "$HAPROXY_CFG"
        echo "wrote: $HAPROXY_CFG"
    fi
    run systemctl enable haproxy
    if systemctl is-active -q haproxy; then run systemctl reload haproxy; else run systemctl start haproxy; fi
}

echo "== GenX agent LB: $FQDN -> ${AGENT_FQDN[*]}"

# 0. Apache owns 80/443/446 on a role-installed Web box. Without --local-portal it must go (masked: a package
# update or a reboot must not bring it back); with --local-portal install-lb-portal.sh has already moved it to
# 127.0.0.1:8446 and we only check that 80/443/446 are not held by anything but HAProxy.
if [ "$STOP_HTTPD" = 1 ]; then
    run systemctl stop httpd
    run systemctl disable httpd
    run systemctl mask httpd
elif systemctl is-active -q httpd 2>/dev/null && [ "$LOCAL_PORTAL" = 0 ] && [ "$DRY_RUN" = 0 ]; then
    die "httpd is running (it holds 80/443/446). Pass --stop-httpd to stop, disable and mask it, or --local-portal to move it behind HAProxy."
fi

# 1. Packages. SELinux: HAProxy must reach 127.0.0.1:8888 and the agent boxes, and bind 446.
for p in haproxy certbot; do
    rpm -q "$p" >/dev/null 2>&1 || run dnf -y install "$p"
done
if command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled; then
    run setsebool -P haproxy_connect_any 1
fi

# 2. Renewal hooks (written before the first certbot run so a failed issuance never leaves 80 open).
write_file "$HOOK_DIR/pre/genx-acme-open.sh" 755 <<EOF
#!/bin/bash
# certbot pre-hook (install-agent-lb.sh): open 80/tcp at RUNTIME only for the HTTP-01 challenge (HAProxy :80 -> certbot :8888). Fails closed on reboot/reload.
if ! firewall-cmd -q --query-port=80/tcp; then firewall-cmd -q --add-port=80/tcp && touch $ACME_FLAG; fi
exit 0
EOF
write_file "$HOOK_DIR/post/genx-acme-close.sh" 755 <<EOF
#!/bin/bash
# certbot post-hook (install-agent-lb.sh): close the runtime 80/tcp opened by the pre-hook.
if [ -f $ACME_FLAG ]; then firewall-cmd -q --remove-port=80/tcp; rm -f $ACME_FLAG; fi
exit 0
EOF
write_file "$HOOK_DIR/deploy/haproxy-pem.sh" 755 <<EOF
#!/bin/bash
# certbot deploy hook (install-agent-lb.sh, runs after every successful renewal): rebuild the HAProxy combined pem and reload.
set -euo pipefail
D=$FQDN
case " \${RENEWED_DOMAINS:-\$D} " in *" \$D "*) ;; *) exit 0;; esac
L=$LE_DIR/live/\$D; P=/etc/ssl/\$D/\$D.pem
install -d -m 700 /etc/ssl/\$D
umask 077; cat \$L/fullchain.pem \$L/privkey.pem > \$P.new && mv -f \$P.new \$P
haproxy -c -q -f $HAPROXY_CFG && systemctl reload haproxy
logger -t certbot-deploy "rebuilt \$P and reloaded haproxy"
EOF
# The hand-made hooks of the Quintessa conversion do the same as genx-acme-*/haproxy-pem.sh; move them aside so
# 80/tcp and the pem are not handled twice.
for old in "$HOOK_DIR/pre/open-acme-port" "$HOOK_DIR/post/close-acme-port" "$HOOK_DIR/deploy/haproxy-combine"; do
    # certbot runs every EXECUTABLE file in a hook directory, whatever its name: rename and drop the x bit.
    if [ -f "$old" ]; then run mv -f "$old" "$old.replaced-by-genx"; run chmod 0644 "$old.replaced-by-genx"; fi
done

# 3. Certificate. No cert yet: run HAProxy with only the :80 ACME frontend, open 80 at runtime, issue on 8888.
tmpcfg="$(mktemp)"
trap 'rm -f "$tmpcfg"; [ "$DRY_RUN" = 1 ] || bash "$HOOK_DIR/post/genx-acme-close.sh"' EXIT
if [ "$SKIP_CERTBOT" = 1 ]; then
    [ "$DRY_RUN" = 1 ] || [ -s "$PEM" ] || die "--skip-certbot but $PEM is missing"
elif [ -s "$LE_DIR/live/$FQDN/fullchain.pem" ] && { [ -z "$LOGIN_FQDN" ] \
        || openssl x509 -noout -ext subjectAltName -in "$LE_DIR/live/$FQDN/fullchain.pem" 2>/dev/null | grep -qi "DNS:$LOGIN_FQDN\b"; }; then
    echo "cert exists: $LE_DIR/live/$FQDN (renewals: certbot-renew.timer)"
else
    # New cert, or (--login-fqdn) the existing one lacks the login name: (re)issue with both SANs under the same
    # cert name, so the pem path and the deploy hook stay the same. The running full config already routes ACME.
    if ! grep -q '^frontend fe_https' "$HAPROXY_CFG" 2>/dev/null || [ ! -s "$PEM" ]; then
        render_head > "$tmpcfg"
        install_cfg "$tmpcfg"
    fi
    run bash "$HOOK_DIR/pre/genx-acme-open.sh"
    if [ -n "$EMAIL" ]; then acct=(-m "$EMAIL"); else acct=(--register-unsafely-without-email); fi
    names=(-d "$FQDN"); [ -n "$LOGIN_FQDN" ] && names+=(-d "$LOGIN_FQDN")
    run certbot certonly --standalone --http-01-port 8888 --cert-name "$FQDN" --expand "${names[@]}" --non-interactive --agree-tos "${acct[@]}" \
        || die "certbot could not issue ${names[*]} (DNS A record -> this box? 80/tcp reachable?); haproxy keeps its config"
    run bash "$HOOK_DIR/post/genx-acme-close.sh"
fi
if [ "$SKIP_CERTBOT" = 0 ] && { [ ! -s "$PEM" ] || ! cmp -s <(cat "$LE_DIR/live/$FQDN/fullchain.pem" "$LE_DIR/live/$FQDN/privkey.pem" 2>/dev/null) "$PEM"; }; then
    # Build the combined pem the same way the deploy hook does (no reload yet: the full config comes next).
    if [ "$DRY_RUN" = 1 ]; then echo "DRY-RUN: build $PEM (600) from $LE_DIR/live/$FQDN fullchain + privkey"
    else
        D="$FQDN"; L="$LE_DIR/live/$D"
        install -d -m 700 "/etc/ssl/$D"
        ( umask 077; cat "$L/fullchain.pem" "$L/privkey.pem" > "$PEM.new" && mv -f "$PEM.new" "$PEM" )
        echo "wrote: $PEM (600)"
    fi
fi

# 4. Full config.
render_full > "$tmpcfg"
install_cfg "$tmpcfg"
run systemctl enable --now certbot-renew.timer

# 5. Quick self-check (backend health shows on the stats socket a few seconds after a reload).
if [ "$DRY_RUN" = 0 ]; then
    sleep 6
    echo "show stat" | socat stdio /var/lib/haproxy/stats 2>/dev/null \
        | awk -F, '$1=="bk_agents"||$1=="chk_valid8_agent1"||$1=="bk_portal"{print "  "$1"/"$2": "$18}' || true
    echo "NOTE: agent web boxes need GENX_LB_PRIVATE_IP=<this LB's private IP> in the role installer (mod_remoteip)."
    echo "NOTE: install VB-firewall on this box like every other (443/446 through the whitelist ipsets)."
fi
echo "== done"
