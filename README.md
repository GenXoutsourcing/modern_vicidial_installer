# Modern VICIDIAL Installer

VICIDIAL installer for AlmaLinux/Rocky Linux with PHP 8.2, Asterisk 18, WebPhone, Dynamic Portal, SSL support, and the required conference/WebRTC configuration files.

PHP security requirement: new installs require PHP **8.2.35 or newer in the 8.2
branch** for the PHP2Shell fixes (CVE-2026-109618 / CVE-2026-109619).
All three active installers refresh/upgrade PHP packages and stop if the core
packages or CLI/FPM binaries fail verification. This does not update existing
servers; do not rerun a full installer as a production patch procedure.

## Copy & Paste the part below first

Run this first on a fresh server. It clones the installer before the system
update so the filesystem compatibility check can block an unsafe reboot.
Copy the commands directly from this code block. Do not add backslashes before
underscores or paste the repository URL as a Markdown link.

```bash
set -euo pipefail

dnf install -y glibc-langpack-en dnf-plugins-core yum-utils git

localectl set-locale LANG=en_US.UTF-8

timedatectl set-timezone America/New_York

cd /usr/src
if [ -d modern_vicidial_installer/.git ]; then
    cd modern_vicidial_installer
    git pull --ff-only
elif [ -e modern_vicidial_installer ]; then
    echo "ERROR: /usr/src/modern_vicidial_installer exists but is not a Git checkout."
    exit 1
else
    git clone https://github.com/GenXoutsourcing/modern_vicidial_installer.git
    cd modern_vicidial_installer
fi

chmod +x preflight-alma9-filesystem.sh
./preflight-alma9-filesystem.sh

dnf update -y
dnf install -y epel-release
dnf config-manager --set-enabled crb || true

sed -i 's/^SELINUX=.*/SELINUX=disabled/' /etc/selinux/config

dracut --regenerate-all --force
./preflight-alma9-filesystem.sh
```

Do not reboot if either preflight reports `orphan_file`, `FEATURE_C12`, or any
unknown `FEATURE_*` token. Follow its rescue-mode instructions first. After the
update, initramfs rebuild, and second preflight all complete successfully,
reboot explicitly:

```bash
reboot
```

This check is also enforced when an active AlmaLinux 9 installer is started.
It never modifies a filesystem; removing an incompatible feature requires an
offline rescue-mode repair.

## Run the installer after reboot

Log back into the server as root, then run:

```bash
cd /usr/src/modern_vicidial_installer
chmod +x vicidial-main-82.sh
./vicidial-main-82.sh
```

## AlmaLinux 9 installer

For the updated AlmaLinux 9 installer with the newer local assets, SSL/WebRTC fixes, rerun safety, AGC options, and audio-store directory setup, run:

```bash
cd /usr/src/modern_vicidial_installer
chmod +x vicidial_alma9_installer.sh
./vicidial_alma9_installer.sh
```

## Optional: install the GENX modern UI overlay

After VICIDIAL is installed and the web directories exist, install the modern UI overlay with:

```bash
cd /usr/src/modern_vicidial_installer
chmod +x install-genx-overlay.sh
./install-genx-overlay.sh
```

The overlay installer does **not** change stock VICIDIAL PHP files. It installs separate overlay files under `/var/www/html/agc/ui`, `/var/www/html/vicidial/ui`, and `/var/www/html/agc/viciphone`, then enables them with `.user.ini` `auto_prepend_file` entries.

## Optional: install the standalone GenX UI

After VICIDIAL is installed and the app server can reach the intended VICIDial database, install the separate Node/React GenX UI with:

```bash
cd /usr/src/modern_vicidial_installer
sudo ./install-genx-ui.sh
```

The app runs locally on the server and is exposed through Apache at `/genx/`. Installing it also makes the web root `/` redirect to `/genx/`; legacy-only installs keep `/` pointed at the classic VICIdial welcome/login landing. It keeps its own service and build output outside VICIDIAL core files. Human login requires an active VICIdial user at or above the configured minimum user level.

Current branch features include the cleaned manager dashboard, retained
Recordings navigation, role-gated recordings access, bulk user creation,
automatic alias-backed phone provisioning across calling/Asterisk servers, and
generated per-phone SIP secrets.

## Included files

This repo contains the main installer and the files it expects to find in the same directory:

- `vicidial-main-82.sh` - main AlmaLinux/Rocky Linux installer
- `vicidial_alma9_installer.sh` - updated AlmaLinux/Rocky Linux 9 installer
- `extensions.conf` - Asterisk dialplan configuration copied during install
- `confbridge-vicidial.conf` - VICIDIAL conference bridge configuration
- `cpanfile` - required Perl module list used by `cpm install -g`
- `vicidial-enable-webrtc.sh` - WebRTC/WebPhone setup helper
- `viciportal-ssl.conf` - Dynamic Portal SSL vhost template used by the WebRTC helper
- `certbot.sh` - SSL certificate renewal helper used by cron
- `install-genx-overlay.sh` - optional GENX modern UI overlay installer wrapper
- `install-genx-ui.sh` - optional standalone GenX Node/React UI installer
- `genx-ui/` - standalone GenX UI application source
- `genx-vicidial-overlay/` - agent/admin/report overlay files and hosted VICIphone assets
- `tools/genx-cluster-smoke.sh` - read-only cluster/app-server readiness check

## Cluster/app-server smoke check

After installing or clustering a server, run:

```bash
cd /usr/src/modern_vicidial_installer
sudo ./tools/genx-cluster-smoke.sh
```

The check reports local service health, Asterisk process/CLI status, web response, and VICIdial database connectivity without printing the database password. On an app server, `VARDB_server` should point to the intended main VICIdial database host.

## GENX VICIDIAL overlay

The `genx-vicidial-overlay/` folder contains the modern UI overlay files from the GENX VICIDIAL skin work. See `genx-vicidial-overlay/README.md` and `genx-vicidial-overlay/OVERLAY_README.md` for included files, deployment notes, and the required agent testing flow.

## One-link sign-in and single sign-on (portal on 446, optional login FQDN)

Without it, a new user opens `https://<host>:446/valid8.php` to whitelist their IP, then opens the real sign-in on 443
and types the password again. With it, the user opens **one link** (on a cluster, the login FQDN), picks agent or
admin and types user and password **once**. The page whitelists the IP, waits until the firewall lets it through
(it shows "checking access"), then hands the same credentials to the sign-in page in one POST. Admins land in the
admin pages, agents pick their campaign and land in the agent screen. This is the GenX Switch V1 ("v1b") flow.

Two parts, both needed for "type it once":

| Part | Where it runs | What it is |
| --- | --- | --- |
| Portal page | the `:446` portal (on a cluster: the agent LB) | `dynportal-genx/index.php` + `signin.php` |
| Single sign-on | every VICIdial web box people sign in on (admin box, agent web boxes) | `genx-sso/glogin.php` + the login shim `gprepend.php`, installed by `tools/install-genx-sso.sh` |

How the single sign-on works on a web box: `glogin.php` checks the account with VICIdial's own
`user_authorization()`. For an admin (level 7+, not API-only) it starts a session; the shim (one php-fpm
`auto_prepend_file` line) gives stock VICIdial the credentials on every `/vicidial/` page, so the browser's
Basic-auth box never shows. The password copy in the session is AES-256-GCM encrypted and its key is only in a
browser cookie. For an agent it shows the campaign picker and posts once to `/agc/vicidial.php`. API clients and
scripts that send their own Basic credentials are untouched. Once a portal URL is set (`--portal-url`),
`https://<host>/agc/vicidial.php` opened in a browser without credentials goes to the portal; without one the stock
agent form stays.

**Limits.** The single sign-on is for the stock VICIdial pages (`INSTALL_GENX_UI=no`, as on Quintessa). With the
GenX modern UI (`/genx/`) the portal still whitelists and forwards, but that UI asks for the password again. The
portal accepts the password rules of `valid8.php`; `glogin.php` keeps only letters, digits, `-` and `_` (as stock
VICIdial does), so a password with other characters is asked for once more on the sign-in page.

### Single server (role installer)

The role installer copies the portal page into `:446` and writes `inc/genx-signin.inc.php` with the hand-off targets:

| Setting | agents go to | admins go to | password |
| --- | --- | --- | --- |
| `GENX_SSO=yes` (with `INSTALL_GENX_UI=no`) | `https://<host>/vicidial/glogin.php?agent=1` | `https://<DOMAINNAME>/vicidial/glogin.php` | typed once |
| `INSTALL_GENX_UI=yes` (default) | `https://<host>/genx/agent` | `https://<DOMAINNAME>/genx/` | typed again |
| neither | `https://<host>/agc/vicidial.php` | `https://<DOMAINNAME>/vicidial/welcome.php` | typed again |

`GENX_SSO` defaults to `no` (it changes how the admin pages sign in). `GENX_SSO=yes` also runs
`tools/install-genx-sso.sh install`; `GENX_PORTAL_URL=https://<login fqdn>/` names the cluster's portal; with it set the role installer leaves **port 446 closed** in the public zone of that box (the login link is the only door; `GENX_PUBLIC_446=yes` forces it open, `no` closes it without a portal URL).
`<host>` is `GENX_PUBLIC_HOST` (agent LB FQDN on agent web boxes) or `DOMAINNAME`. Override the targets with
`GENX_PORTAL_AGENT_URL` / `GENX_PORTAL_ADMIN_URL` (plain `https://` URLs). The old `valid8.php` page stays on the
same port. The express installer and `vicidial-main-82.sh` install the portal page but write no targets: it then
falls back to the portal's `$PORTAL_redirecturl`.

On an existing box: `bash tools/install-genx-sso.sh install --host <box fqdn> [--portal-url https://<login fqdn>/]`
(`--dry-run` first; `check` is read-only; `rollback` restores stock sign-in at once).

### Cluster behind an agent LB (login FQDN)

The LB runs the portal itself (Apache + PHP on `127.0.0.1:8446`, TLS by HAProxy). The LB firewall forwards 443 to
446 for IPs that are not whitelisted, and the **login FQDN** always shows the portal, so one link works for
everyone. **The login FQDN is a parameter** (`--login-fqdn`), pick any name that points at the LB, e.g.
`login.<customer>.genxcontactcenter.com`. The agent web boxes need `GENX_LB_PRIVATE_IP=<LB private IP>` in the
role installer (trusted proxy for the real client IP).

Tools: `tools/install-agent-lb.sh` (HAProxy, certificate, renewal hooks), `tools/install-lb-portal.sh`
(portal, firewall) and `tools/install-genx-sso.sh` (single sign-on on the web boxes). Offline test:
`bash tools/test-install-agent-lb.sh`. See `tools/README.md` for the options.

### Runbook for an existing cluster (worked example: Quintessa)

Quintessa: LB `agent.quintessamarketing.genxcontactcenter.com` (104.254.244.76), agent boxes `agent1.`/`agent2.quintessamarketing.genxcontactcenter.com` (192.168.0.23/.24), admin box
`admin.quintessamarketing.genxcontactcenter.com`, login FQDN `login.quintessamarketing.genxcontactcenter.com`. Every step changes a live server: do them one at a time, in a quiet hour,
with a console or second session open on the box.

1. **DNS.** `A login.quintessamarketing.genxcontactcenter.com -> 104.254.244.76` (same address as the LB).
   Check: `dig +short login.quintessamarketing.genxcontactcenter.com`.
2. **Agent boxes: real client IP.** Write `/etc/httpd/conf.d/genx-remoteip.conf` (role installer
   `GENX_LB_PRIVATE_IP=<LB private IP>`, or by hand with the same content), `apachectl configtest`, reload.
3. **Single sign-on on agent1, agent2 and the admin box.** Update the repo checkout on each box, then:
   ```bash
   bash tools/install-genx-sso.sh install --host <this box's fqdn> --dry-run
   ```
   Read the dry run, then run it without `--dry-run`. It adds one php-fpm pool line, reloads php-fpm and runs a
   smoke test; on any failure it restores the pool file. From now on `/vicidial/admin.php` on that box shows the
   GenX sign-in page instead of the browser's password box. Agents see no change yet: **leave out `--portal-url`
   until the portal answers** (after step 5), then **re-run the same command on each box right away** with
   `--portal-url https://login.quintessamarketing.genxcontactcenter.com/` so the plain agent address and "log in
   again" go to the portal. From then on the login link is the only sign-in page: `glogin.php` sends every plain visit there, including
   admin sign-out and an expired session. This is required, not optional: `glogin.php` accepts the portal's hand-off only from the
   URL in `/etc/genx/portal-url`; without it the login link ends on "Please try again." and asks for the password again.
4. **Portal on the LB.** The LB is a role-installed Web box whose Apache was stopped, disabled and masked when it was
   converted to HAProxy. Update the repo checkout on the LB, then, with HAProxy still running as is:
   ```bash
   bash tools/install-lb-portal.sh portal --fqdn agent.quintessamarketing.genxcontactcenter.com \
       --agent-url "https://agent.quintessamarketing.genxcontactcenter.com/vicidial/glogin.php?agent=1" \
       --admin-url https://admin.quintessamarketing.genxcontactcenter.com/vicidial/glogin.php --dry-run
   ```
   Read the dry run, then run it without `--dry-run`. It unmasks Apache and binds it to `127.0.0.1:8446` only.
   HAProxy keeps 80/443/446.
5. **HAProxy + certificate.** Adds the login name to the certificate (`--expand`, under the same cert name, so the
   pem path stays) and re-renders `haproxy.cfg` (a backup `haproxy.cfg.pre-genx-lb-<ts>` is kept). The Quintessa
   renewal hooks are renamed `*.replaced-by-genx`.
   ```bash
   bash tools/install-agent-lb.sh --fqdn agent.quintessamarketing.genxcontactcenter.com \
       --agent 192.168.0.23:agent1.quintessamarketing.genxcontactcenter.com \
       --agent 192.168.0.24:agent2.quintessamarketing.genxcontactcenter.com \
       --email <le email> --local-portal --login-fqdn login.quintessamarketing.genxcontactcenter.com --dry-run
   ```
   Compare the dry-run diff with `bash tools/install-agent-lb.sh --render ...` (prints the config only), then run it
   for real. Check: `bash tools/install-lb-portal.sh check --fqdn agent.quintessamarketing.genxcontactcenter.com --login-fqdn login.quintessamarketing.genxcontactcenter.com`.
   At this point `https://login.quintessamarketing.genxcontactcenter.com/` shows the portal for everyone and signs people in with one password, and
   `https://agent.quintessamarketing.genxcontactcenter.com/` still reaches the agent boxes for whitelisted IPs. Add `--sticky` only if admins will
   sign in through the LB name (their session lives on one agent box).
6. **Firewall (last, and the only step that changes who reaches 443).**
   `bash tools/install-lb-portal.sh firewall --dry-run`, then without `--dry-run`. IPs that are not whitelisted now
   get the portal on 443 too. Test from a non-whitelisted IP and from a whitelisted one before you tell anyone.
   With `--login-fqdn`, **only the login name is open to a non-whitelisted IP**: the LB name closes the connection
   (and `:446` on the LB name too) until that IP has signed in on the login link.
   On an existing cluster also close the web boxes' own portal port (agent boxes and admin box), which the role installer
   opened before: `firewall-cmd --zone=public --remove-port=446/tcp` and the same with `--permanent` (no reload needed).
7. **Rollback**, newest first: `bash tools/install-lb-portal.sh rollback-firewall`; re-render HAProxy without
   `--local-portal` (or copy back the `haproxy.cfg.pre-genx-lb-*` backup) and reload;
   `bash tools/install-lb-portal.sh rollback-portal` (stops, disables and masks Apache again);
   `bash tools/install-genx-sso.sh rollback` on each web box (stock sign-in is back at once). Backups of the
   firewalld directory, `httpd.conf`, `conf.d` and `haproxy.cfg` are in `/root/genx-lb-portal-backup/<UTC time>/`.
   Files the portal step parked are `*.genx-lb-off` in `/etc/httpd/conf.d/`.

## SSL and firewall notes

If you do not install the SSL certificate during the initial install, you may need to temporarily turn the firewall off before trying again after a reboot. Turn it back on after the certificate is working.

By default, port `443` may be left open publicly so you can log in and change the default password. After setup is complete, review the firewall rules and remove public access you do not need.

If you use a public domain, make sure the domain points to the server before running the SSL/WebPhone portion of the installer.

## Target system

This installer is intended for a fresh AlmaLinux/Rocky Linux server. It installs and configures VICIDIAL components, PHP 8.2 packages, MariaDB, Asterisk 18, DAHDI/libpri pieces, Dynamic Portal files, WebRTC support, and related services.

Use a clean server whenever possible. Running this over an existing production VICIDIAL system can overwrite configuration files.
