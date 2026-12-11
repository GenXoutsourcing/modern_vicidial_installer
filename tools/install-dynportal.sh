#!/bin/bash
# Installs the DynPortal (ViciBox IP validation portal, port 446) from dynportal.zip.
# Usage: install-dynportal.sh <dynportal.zip> [docroot]   (default docroot /var/www/vhosts/dynportal)
# Login review 2026-12 (S5/S6/S7): the docroot never holds the source zip, debug output, backups/diffs
# or stock leftovers; files are root-owned and read-only to Apache; the plaintext :81 vhost is not installed.
# Idempotent: safe on a re-run over an older portal install.
set -Eeuo pipefail
zip=${1:?usage: install-dynportal.sh <dynportal.zip> [docroot]}
root=${2:-/var/www/vhosts/dynportal}
[ -f "$zip" ] || { echo "ERROR: missing $zip" >&2; exit 1; }
# Apache must traverse both directories even when the caller uses umask 077.
install -d -m 0755 "$(dirname "$root")" "$root"
unzip -o -q "$zip" -d "$root"
rm -f "$root/dynportal.zip" "$root/debug.txt" "$root/inc/CHANGES" "$root/inc/AGI" "$root/inc/functions.inc.php.diff"
find "$root" -type f \( -name '*.bak' -o -name '*.diff' -o -name '*.orig' -o -name '*~' \) -delete
rm -rf "$root/etc"
rm -f /etc/httpd/conf.d/viciportal.conf
chown -R root:root "$root"
find "$root" -type d -exec chmod 0755 {} +
find "$root" -type f -exec chmod 0644 {} +
# One-link sign-in (index.php = DirectoryIndex, signin.php = its JSON step) ships next to the zip, not in it, so
# valid8.php / dynportal.zip stay untouched. inc/genx-signin.inc.php (targets) is written by the role installer
# (write_genx_signin_targets) or tools/install-lb-portal.sh; without it signin.php falls back to $PORTAL_redirecturl.
genx_src="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/dynportal-genx"
if [ -f "$genx_src/index.php" ] && [ -f "$genx_src/signin.php" ]; then
    install -m 0644 "$genx_src/index.php" "$genx_src/signin.php" "$root/"
else
    echo "WARNING: $genx_src missing: the one-link sign-in page is not installed (valid8.php still works)." >&2
fi
echo "DynPortal installed in $root (root:root, files 0644)."

# No version banners (S5): Server: Apache only, no X-Powered-By on any vhost. php-fpm/httpd pick these up on restart.
install -d -m 0755 /etc/httpd/conf.d /etc/php.d
printf '%s\n' "# GenX login review 2026-12 (S5): no version banner" "ServerTokens Prod" "ServerSignature Off" > /etc/httpd/conf.d/genx-servertokens.conf
printf '%s\n' "; GenX login review 2026-12 (S5): no X-Powered-By" "expose_php = Off" > /etc/php.d/99-genx-expose-php.ini
chmod 0644 /etc/httpd/conf.d/genx-servertokens.conf /etc/php.d/99-genx-expose-php.ini

# Per-IP brute-force limit (S4/A5): fail2ban reads the GENX_PORTAL_FAIL (valid8.php, syslog id genx-portal) and
# GENX_LOGIN_FAIL (glogin.php, id genx-login) lines from journald; 10 failures in 10 min = 1 h ban on 443/446.
# Management IPs (the installer's firewall accept rules) and private ranges are never banned.
# GENX_PORTAL_FAIL2BAN=no skips it. A package/start failure only warns.
if [ "${GENX_PORTAL_FAIL2BAN:-yes}" = "yes" ]; then
    if rpm -q fail2ban-server fail2ban-firewalld >/dev/null 2>&1 || dnf install -y fail2ban-server fail2ban-firewalld; then
        install -d -m 0755 /etc/fail2ban/filter.d /etc/fail2ban/jail.d /usr/local/sbin
        # Never ban a whitelisted office/NAT IP (agent outage): exit 0 = ignore. Checks the VB-firewall
        # ipsets through firewall-cmd (works on the nftables and iptables backends; `ipset test` does not see
        # nftables sets): whiteips + dynamiclist by entry, whitenets by CIDR match.
        cat > /usr/local/sbin/genx-f2b-ignore <<'F2B'
#!/bin/bash
# fail2ban ignorecommand for the genx-portal jail: exit 0 when $1 is in ViciWhite or the portal list.
ip=${1:-}
[[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || exit 1
for s in whiteips dynamiclist; do
    firewall-cmd --ipset="$s" --query-entry="$ip" >/dev/null 2>&1 && exit 0
done
ip2int() { local a b c d; IFS=. read -r a b c d <<< "$1"; echo $(( (10#$a << 24) + (10#$b << 16) + (10#$c << 8) + 10#$d )); }
i=$(ip2int "$ip")
for n in $(firewall-cmd --ipset=whitenets --get-entries 2>/dev/null); do
    net=${n%/*}; len=32
    [ "$net" != "$n" ] && len=${n#*/}
    [[ "$net" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ && "$len" =~ ^[0-9]+$ && "$len" -le 32 ]] || continue
    m=$(( len == 0 ? 0 : (0xFFFFFFFF << (32 - len)) & 0xFFFFFFFF ))
    [ $(( i & m )) -eq $(( $(ip2int "$net") & m )) ] && exit 0
done
exit 1
F2B
        chmod 0755 /usr/local/sbin/genx-f2b-ignore
        cat > /etc/fail2ban/filter.d/genx-portal.conf <<'F2B'
# GenX: DynPortal (valid8.php) and admin/agent sign-in (glogin.php) failures. Lines carry no password.
[Definition]
failregex = GENX_(?:PORTAL|LOGIN)_FAIL user=\S* ip=<HOST>\s*$
ignoreregex =
journalmatch = SYSLOG_IDENTIFIER=genx-portal + SYSLOG_IDENTIFIER=genx-login
F2B
        cat > /etc/fail2ban/jail.d/genx-portal.local <<'F2B'
# GenX login review 2026-12 (S4): per-IP limit for the portal (446) and the sign-in page (443).
[genx-portal]
enabled   = true
backend   = systemd
filter    = genx-portal
port      = 443,446
protocol  = tcp
banaction = firewallcmd-ipset
maxretry  = 10
findtime  = 600
bantime   = 3600
ignoreip  = 127.0.0.1/8 ::1 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 74.208.178.234 12.170.243.178 74.208.129.213 45.3.191.82 167.99.6.117
# ViciWhite (whiteips/whitenets) and portal-validated (dynamiclist) IPs are never banned.
ignorecommand = /usr/local/sbin/genx-f2b-ignore <ip>
F2B
        chmod 0644 /etc/fail2ban/filter.d/genx-portal.conf /etc/fail2ban/jail.d/genx-portal.local
        systemctl enable fail2ban >/dev/null 2>&1 || echo "WARNING: could not enable fail2ban"
        systemctl restart fail2ban >/dev/null 2>&1 || echo "WARNING: fail2ban did not start now; it starts on boot (check: fail2ban-client status genx-portal)"
    else
        echo "WARNING: fail2ban packages not installed (EPEL?); the portal has no per-IP limit until they are."
    fi
fi
