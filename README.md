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

## One-link sign-in (portal on 446, optional login FQDN)

Without it, a new user opens `https://<host>:446/valid8.php` to whitelist their IP, then opens the real sign-in on 443.
With it, the user opens **one link** (on a cluster, the login FQDN) and gets the GenX Contact Center sign-in page:
agent or admin, user and password. After a good password the page waits until the firewall lets the IP through
(it shows "checking access"), then sends the user on to the real sign-in.

**Users still type their password twice**: once on this page (it whitelists the IP), once on the VICIdial/GenX
sign-in it hands them to. A real single sign-in is not part of this change. It would take a server endpoint on the
agent/admin side that accepts a signed hand-off from the portal and starts the session there (for the React UI at
`/genx/` that means a new login endpoint that returns the bearer token, plus the agent's phone login and phone
password, which the portal does not have; stock `admin.php` uses HTTP Basic auth and cannot take a hand-off at all).

### Single server (role installer)

Nothing to set. The role installer copies `dynportal-genx/index.php` and `signin.php` into the portal (`:446`) and
writes `inc/genx-signin.inc.php` with the hand-off targets:

| `INSTALL_GENX_UI` | agents go to | admins go to |
| --- | --- | --- |
| `yes` (default) | `https://<host>/genx/agent` | `https://<DOMAINNAME>/genx/` |
| `no` | `https://<host>/agc/vicidial.php` | `https://<DOMAINNAME>/vicidial/welcome.php` |

`<host>` is `GENX_PUBLIC_HOST` (agent LB FQDN on agent web boxes) or `DOMAINNAME`. Override with
`GENX_PORTAL_AGENT_URL` / `GENX_PORTAL_ADMIN_URL` (plain `https://` URLs). The old `valid8.php` page stays on the
same port. The express installer and `vicidial-main-82.sh` install the new pages but write no targets: the page then
falls back to the portal's `$PORTAL_redirecturl`.

### Cluster behind an agent LB (login FQDN)

The LB runs the portal itself (Apache + PHP on `127.0.0.1:8446`, TLS by HAProxy). The LB firewall forwards 443 to
446 for IPs that are not whitelisted, and the **login FQDN** always shows the portal, so one link works for
everyone. **The login FQDN is a parameter** (`--login-fqdn`), pick any name that points at the LB, e.g.
`login.<customer>.genxcontactcenter.com`. The agent web boxes need `GENX_LB_PRIVATE_IP=<LB private IP>` in the
role installer (trusted proxy for the real client IP).

Tools: `tools/install-agent-lb.sh` (HAProxy, certificate, renewal hooks) and `tools/install-lb-portal.sh`
(portal, firewall). Offline test: `bash tools/test-install-agent-lb.sh`. See `tools/README.md` for the options.

### Runbook for an existing cluster (worked example: Quintessa)

Quintessa: LB `agent.quintessamarketing.genxcontactcenter.com` (104.254.244.76), agent boxes
`agent1.`/`agent2.quintessamarketing.genxcontactcenter.com` (192.168.0.23/.24), login FQDN
`login.quintessamarketing.genxcontactcenter.com`. Every step changes a live server: do them one at a time, in a
quiet hour, with a console or second session open on the LB.

1. **DNS.** `A login.quintessamarketing.genxcontactcenter.com -> 104.254.244.76` (same address as the LB).
   Check: `dig +short login.quintessamarketing.genxcontactcenter.com`.
2. **Agent boxes.** Re-run the role installer's web step (or write the file by hand) with
   `GENX_LB_PRIVATE_IP=<LB private IP>` so `/etc/httpd/conf.d/genx-remoteip.conf` exists, then `apachectl configtest`
   and reload.
3. **Portal on the LB.** The LB is a role-installed Web box whose Apache was stopped, disabled and masked when it was
   converted to HAProxy. Update the repo checkout on the LB, then, with HAProxy still running as is:
   ```bash
   bash tools/install-lb-portal.sh portal --fqdn agent.quintessamarketing.genxcontactcenter.com \
       --agent-url https://agent.quintessamarketing.genxcontactcenter.com/genx/agent \
       --admin-url https://<admin box fqdn>/genx/ --dry-run
   ```
   Read the dry run, then run it without `--dry-run`. It unmasks Apache and binds it to `127.0.0.1:8446` only.
   HAProxy keeps 80/443/446.
4. **HAProxy + certificate.** Adds the login name to the certificate (`--expand`, under the same cert name, so the
   pem path stays) and re-renders `haproxy.cfg` (a backup `haproxy.cfg.pre-genx-lb-<ts>` is kept). The Quintessa
   renewal hooks are renamed `*.replaced-by-genx`.
   ```bash
   bash tools/install-agent-lb.sh --fqdn agent.quintessamarketing.genxcontactcenter.com \
       --agent 192.168.0.23:agent1.quintessamarketing.genxcontactcenter.com \
       --agent 192.168.0.24:agent2.quintessamarketing.genxcontactcenter.com \
       --email <le email> --local-portal --login-fqdn login.quintessamarketing.genxcontactcenter.com --dry-run
   ```
   Compare the dry-run diff with `bash tools/install-agent-lb.sh --render ...` (prints the config only), then run it
   for real. Check the portal: `bash tools/install-lb-portal.sh check --fqdn agent.quintessamarketing.genxcontactcenter.com --login-fqdn login.quintessamarketing.genxcontactcenter.com`.
   At this point `https://login.quintessamarketing.genxcontactcenter.com/` already shows the portal for everyone, and
   `https://agent.quintessamarketing.genxcontactcenter.com/` still reaches the agent boxes for whitelisted IPs.
5. **Firewall (last, and the only step that changes who reaches 443).**
   `bash tools/install-lb-portal.sh firewall --dry-run`, then without `--dry-run`. IPs that are not whitelisted now
   get the portal on 443 too. Test from a non-whitelisted IP and from a whitelisted one before you tell anyone.
6. **Rollback**, newest first: `bash tools/install-lb-portal.sh rollback-firewall`; re-render HAProxy without
   `--local-portal` (or copy back the `haproxy.cfg.pre-genx-lb-*` backup) and reload;
   `bash tools/install-lb-portal.sh rollback-portal` (stops, disables and masks Apache again). Backups of the
   firewalld directory, `httpd.conf`, `conf.d` and `haproxy.cfg` are in `/root/genx-lb-portal-backup/<UTC time>/`.
   Files the portal step parked are `*.genx-lb-off` in `/etc/httpd/conf.d/`.

## SSL and firewall notes

If you do not install the SSL certificate during the initial install, you may need to temporarily turn the firewall off before trying again after a reboot. Turn it back on after the certificate is working.

By default, port `443` may be left open publicly so you can log in and change the default password. After setup is complete, review the firewall rules and remove public access you do not need.

If you use a public domain, make sure the domain points to the server before running the SSL/WebPhone portion of the installer.

## Target system

This installer is intended for a fresh AlmaLinux/Rocky Linux server. It installs and configures VICIDIAL components, PHP 8.2 packages, MariaDB, Asterisk 18, DAHDI/libpri pieces, Dynamic Portal files, WebRTC support, and related services.

Use a clean server whenever possible. Running this over an existing production VICIDIAL system can overwrite configuration files.
