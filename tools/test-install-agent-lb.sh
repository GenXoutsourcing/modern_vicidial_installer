#!/bin/bash
# Offline test for install-agent-lb.sh (no root, no network): --render must reproduce the Quintessa agent LB's
# haproxy.cfg as built (non-comment lines), handle a single agent, the one-link sign-in variants (--local-portal,
# --login-fqdn) and reject bad input.
#   bash tools/test-install-agent-lb.sh      exit 0 = all PASS
set -uo pipefail
T="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/install-agent-lb.sh"
fail=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

LB=agent.quintessamarketing.genxcontactcenter.com
A1=agent1.quintessamarketing.genxcontactcenter.com
A2=agent2.quintessamarketing.genxcontactcenter.com
LOGIN=login.quintessamarketing.genxcontactcenter.com
PROBE=/genx-signin-probe.svg

expected_quintessa() {
    cat <<'EOF'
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

frontend fe_https
    bind *:443 ssl crt /etc/ssl/agent.quintessamarketing.genxcontactcenter.com/agent.quintessamarketing.genxcontactcenter.com.pem
    http-request set-header X-Forwarded-Proto https
    default_backend bk_agents

backend bk_agents
    balance leastconn
    option httpchk GET /agc/vicidial.php
    http-check expect status 200
    server agent1 192.168.0.23:443 ssl verify none sni str(agent1.quintessamarketing.genxcontactcenter.com) check inter 5s fall 3 rise 2
    server agent2 192.168.0.24:443 ssl verify none sni str(agent2.quintessamarketing.genxcontactcenter.com) check inter 5s fall 3 rise 2

frontend fe_dynportal
    bind *:446 ssl crt /etc/ssl/agent.quintessamarketing.genxcontactcenter.com/agent.quintessamarketing.genxcontactcenter.com.pem
    redirect prefix https://agent1.quintessamarketing.genxcontactcenter.com:446 code 302 if { nbsrv(chk_valid8_agent1) gt 0 }
    redirect prefix https://agent2.quintessamarketing.genxcontactcenter.com:446 code 302

backend chk_valid8_agent1
    option httpchk GET /valid8.php
    http-check expect status 200
    server agent1 192.168.0.23:446 ssl verify none sni str(agent1.quintessamarketing.genxcontactcenter.com) check inter 3s fall 2 rise 2
EOF
}
nocomment() { grep -v '^ *#'; }

out="$(bash "$T" --render --fqdn $LB --agent 192.168.0.23:$A1 --agent 192.168.0.24:$A2)"
if diff <(printf '%s\n' "$out" | nocomment) <(expected_quintessa) >/dev/null; then ok "render = Quintessa agent LB as built"
else bad "render differs from the Quintessa agent LB:"; diff <(printf '%s\n' "$out" | nocomment) <(expected_quintessa); fi
outs="$(bash "$T" --render --sticky --fqdn $LB --agent 192.168.0.23:$A1 --agent 192.168.0.24:$A2)"
if printf '%s\n' "$outs" | grep -q '^    cookie GXLB insert indirect nocache httponly secure' \
    && printf '%s\n' "$outs" | grep -q 'server agent2 .* cookie a2$' \
    && diff <(printf '%s\n' "$outs" | grep -v 'cookie GXLB' | sed 's/ cookie a[0-9]*$//') <(printf '%s\n' "$out") >/dev/null
then ok "--sticky: GXLB cookie on bk_agents only"; else bad "--sticky render"; fi
printf '%s\n' "$out" | grep -q 'cookie GXLB\|genxswitch' && bad "render has a sticky cookie or a GenX Switch name" || ok "no sticky cookie, no GenX Switch name"

out1="$(bash "$T" --render --fqdn lb.example.com --agent 10.0.0.5:agent1.example.com)"
if printf '%s\n' "$out1" | grep -q 'server agent1 10.0.0.5:443 ' \
    && [ "$(printf '%s\n' "$out1" | grep -c 'redirect prefix https://agent1.example.com:446')" = 2 ] \
    && ! printf '%s\n' "$out1" | grep -q agent2; then ok "single agent: no agent2, DynPortal falls back to agent1"
else bad "single agent render"; fi

out3="$(bash "$T" --render --fqdn lb.example.com --agent 10.0.0.5:a1.example.com --agent 10.0.0.6:a2.example.com --agent 10.0.0.7:a3.example.com)"
printf '%s\n' "$out3" | grep -q 'server agent3 10.0.0.7:443 ' && ok "three agents: agent3" || bad "three agents"

# --local-portal: 446 = the LB's own portal on 127.0.0.1:8446, no 302 to the agents, probe 404 there / 200 on 443, rest unchanged.
outp="$(bash "$T" --render --local-portal --fqdn $LB --agent 192.168.0.23:$A1 --agent 192.168.0.24:$A2)"
fe443p="$(printf '%s\n' "$outp" | sed -n '/^frontend fe_https/,/^backend bk_agents/p')"
fe446p="$(printf '%s\n' "$outp" | sed -n '/^frontend fe_dynportal/,/^backend bk_portal/p')"
if printf '%s\n' "$outp" | grep -q '^    server portal 127.0.0.1:8446 check' \
    && printf '%s\n' "$outp" | grep -q '^    option httpclose$' \
    && printf '%s\n' "$fe446p" | grep -qxF "    http-request return status 404 content-type text/plain string \"Not found\" if { path $PROBE }" \
    && printf '%s\n' "$fe443p" | grep -qF "http-request return status 200 content-type image/svg+xml string" \
    && printf '%s\n' "$fe443p" | grep -qF "if { path $PROBE }" \
    && printf '%s\n' "$fe443p" | grep -qx '    default_backend bk_agents' \
    && ! printf '%s\n' "$outp" | grep -q 'redirect prefix' \
    && diff <(printf '%s\n' "$out" | sed '/^frontend fe_https/,$d' | nocomment) <(printf '%s\n' "$outp" | sed '/^frontend fe_https/,$d' | nocomment) >/dev/null \
    && diff <(printf '%s\n' "$out" | sed -n '/^backend bk_agents/,/^frontend fe_dynportal/p' | nocomment) <(printf '%s\n' "$outp" | sed -n '/^backend bk_agents/,/^frontend fe_dynportal/p' | nocomment) >/dev/null
then ok "--local-portal: local 446 portal, probe 404 on 446 / 200 on 443, 80 and agent backend unchanged"; else bad "--local-portal render"; fi

# --login-fqdn: on 443, Host <login> = bk_portal (whitelisted IPs too) with 446's path rules; nothing else changes.
outl="$(bash "$T" --render --local-portal --login-fqdn $LOGIN --fqdn $LB --agent 192.168.0.23:$A1 --agent 192.168.0.24:$A2)"
fe443="$(printf '%s\n' "$outl" | sed -n '/^frontend fe_https/,/^backend bk_agents/p')"
if printf '%s\n' "$fe443" | grep -qx "    acl login_host hdr(host),field(1,:) -i $LOGIN" \
    && printf '%s\n' "$fe443" | grep -qx '    use_backend bk_portal if login_host' \
    && printf '%s\n' "$fe443" | grep -qxF "    http-request return status 404 content-type text/plain string \"Not found\" if login_host { path $PROBE }" \
    && printf '%s\n' "$fe443" | grep -qxF '    http-request redirect location / code 302 if login_host !login_page !login_asset' \
    && printf '%s\n' "$fe443" | grep -qxF '    http-response set-header X-Frame-Options DENY if { var(txn.gx_login) -m bool }' \
    && printf '%s\n' "$fe443" | grep -qx '    default_backend bk_agents' \
    && ! printf '%s\n' "$outl" | grep -q 'redirect prefix'
then ok "--login-fqdn: 443 Host $LOGIN = local portal, others default to bk_agents"; else bad "--login-fqdn render"; fi
# the login host's 404 comes before the generic 200 probe answer (first matching return wins)
l404="$(printf '%s\n' "$fe443" | grep -n 'return status 404' | head -1 | cut -d: -f1)"
l200="$(printf '%s\n' "$fe443" | grep -n 'return status 200' | head -1 | cut -d: -f1)"
[ -n "$l404" ] && [ -n "$l200" ] && [ "$l404" -lt "$l200" ] && ok "--login-fqdn: probe 404 on the login host precedes the 200 answer" || bad "probe rule order on 443"
a446="$(printf '%s\n' "$outl" | sed -n '/^frontend fe_dynportal/,$p' | grep -E 'acl portal_(page|asset)' | sed 's/acl portal_[a-z]* //')"
a443="$(printf '%s\n' "$fe443" | grep -E 'acl login_(page|asset)' | sed 's/acl login_[a-z]* //')"
[ -n "$a446" ] && [ "$a446" = "$a443" ] && ok "--login-fqdn: 443 login paths = 446 portal paths" || bad "--login-fqdn path ACLs differ from 446"
if diff <(printf '%s\n' "$outl" | grep -v -e 'login_' -e 'gx_login' -e 'one-link sign-in: Host') <(printf '%s\n' "$outp") >/dev/null; then
    ok "--login-fqdn: only the login lines are added"; else bad "--login-fqdn changes more than the login lines"; fi
fe446l="$(printf '%s\n' "$outl" | sed -n '/^frontend fe_dynportal/,/^backend bk_portal/p')"
p404="$(printf '%s\n' "$fe446l" | grep -n 'status 404' | cut -d: -f1)"; rej="$(printf '%s\n' "$fe446l" | grep -n 'http-request reject unless login_host' | cut -d: -f1)"
[ -n "$p404" ] && [ -n "$rej" ] && [ "$p404" -lt "$rej" ] && ! printf '%s\n' "$outp" | grep -q 'http-request reject' \
    && ok "--login-fqdn: 446 answers the login name only (probe 404 first); no reject without it" || bad "--login-fqdn 446 host limit"
if bash "$T" --render --login-fqdn $LOGIN --fqdn lb.example.com --agent 10.0.0.5:a.example.com >/dev/null 2>&1; then
    bad "accepted --login-fqdn without --local-portal"; else ok "rejects --login-fqdn without --local-portal"; fi
if bash "$T" --render --local-portal --login-fqdn $LB --fqdn $LB --agent 10.0.0.5:a.example.com >/dev/null 2>&1; then
    bad "accepted --login-fqdn equal to --fqdn"; else ok "rejects --login-fqdn equal to --fqdn"; fi
if bash "$T" --render --stop-httpd --local-portal --fqdn lb.example.com --agent 10.0.0.5:a.example.com >/dev/null 2>&1; then
    bad "accepted --stop-httpd with --local-portal"; else ok "rejects --stop-httpd with --local-portal"; fi

for args in "--fqdn lb.example.com" "--fqdn lb.example.com --agent 10.0.0.5" "--fqdn lb.example.com --agent 10.0.0.300:a.example.com" \
    "--fqdn 'bad host' --agent 10.0.0.5:a.example.com" "--fqdn lb.example.com --agent 10.0.0.5:lb.example.com" \
    "--fqdn lb.example.com --agent '10.0.0.5:a.example.com;reboot'" "--fqdn lb.example.com --agent 10.0.0.5:a.example.com --local-portal --login-fqdn 'x y.example.com'"; do
    if eval bash "\"$T\"" --render "$args" >/dev/null 2>&1; then bad "accepted bad input: $args"; else ok "rejects: $args"; fi
done

exit "$fail"
