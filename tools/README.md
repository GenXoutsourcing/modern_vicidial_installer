# GenX Installer Tools

These helpers are read-only checks for validating sandbox and app-server installs.

## Cluster Smoke Check

Run this after installing or clustering a VICidial/App server:

```bash
sudo ./tools/genx-cluster-smoke.sh
```

It verifies:

- Local hostname and IPs
- VICIdial DB target from `/etc/astguiclient.conf`
- MariaDB, Apache, cron, and rc-local service state
- Asterisk process and CLI response
- Local HTTP/HTTPS response
- VICIdial DB connectivity without printing the database password

For an app server, `VARDB_server` should resolve to the intended main VICIdial database host.

## Audio Store Sync Patch

```bash
sudo ./tools/patch-audio-store-sync.sh
```

Idempotent. Removes the stray whitespace around the PHP tags in stock
`/var/www/html/vicidial/classAudioFile.php` (it leaks a blank first line into
every `audio_store.php` response) and adds a guard to
`/usr/share/astguiclient/ADMIN_audio_store_sync.pl` so a blank LIST entry is
skipped instead of being "downloaded" onto the sounds directory, which mailed
root and forced a music-on-hold rebuild plus `res_musiconhold` reload on every
run. Both installers run it after `install.pl`; re-run it after a VICIdial
upgrade re-copies the stock files. Pristine copies are kept as `*.orig-genx`.

## DynPortal Install

`install-dynportal.sh` installs the port-446 IP validation portal from
`assets/dynportal.zip`. The installers call it; run it by hand to bring an
existing box up to the hardened portal:

```bash
sudo ./tools/install-dynportal.sh assets/dynportal.zip
```

It unpacks the portal as `root:root`, removes the plaintext `:81` vhost and
stock leftovers, turns off version banners and installs the `genx-portal`
fail2ban jail (`GENX_PORTAL_FAIL2BAN=no` skips the jail). A hand run resets
`inc/defaults.inc.php`, so set `$PORTAL_redirecturl` there again afterwards,
then reload Apache. The firewall change in `assets/firewall.zip` is separate:
on a live box run
`firewall-cmd --permanent --zone=trusted --remove-source=ipset:dynamiclist --remove-source=ipset:dynamic && firewall-cmd --reload`.

## One-link sign-in on an agent LB

See the README section "One-link sign-in and single sign-on" for what it does, its limits and the runbook for an
existing cluster. The tools:

```bash
bash tools/install-agent-lb.sh --render --fqdn <lb fqdn> --agent <ip>:<agent fqdn> ... [--local-portal [--login-fqdn <login fqdn>]]
bash tools/install-agent-lb.sh --fqdn <lb fqdn> --agent <ip>:<agent fqdn> ... (--email <addr> | --no-email | --skip-certbot) [--local-portal [--login-fqdn <login fqdn>]] [--stop-httpd] [--sticky] [--dry-run]
bash tools/install-lb-portal.sh portal|firewall|check|rollback-firewall|rollback-portal ...
bash tools/install-genx-sso.sh install|check|rollback [--host <box fqdn>] [--portal-url https://<login fqdn>/] [--dry-run]
bash tools/test-install-agent-lb.sh
```

- `install-agent-lb.sh` renders the HAProxy config the Quintessa agent LB runs (443 re-encrypted to the agent boxes,
  80 = ACME to certbot standalone on 8888, 446 = 302 to agent 1/2). `--render` needs no root and changes nothing.
  `--local-portal` makes 446 the LB's own portal (Apache on 127.0.0.1:8446); `--login-fqdn` is the sign-in name that
  shows the portal on 443 for everyone (it is added to the certificate). `--stop-httpd` stops, disables and masks
  Apache on a role-installed box that becomes a plain LB (not with `--local-portal`). It moves the hand-made Quintessa
  certbot hooks aside and installs its own (80/tcp is opened at runtime only, during renewal).
- `install-lb-portal.sh portal` needs a role-installed Web box (it installs no PHP and runs
  `ensure-patched-php.sh --check`), moves Apache to `127.0.0.1:8446`, parks `conf.d` files with `Listen` or
  `SSLEngine`, installs the portal (`install-dynportal.sh`) and writes `inc/genx-signin.inc.php`.
  `firewall` adds the zone `genxwl` and the 443 -> 446 forward for everyone else; `check` is read-only.
- `install-genx-sso.sh` runs on the VICIdial web boxes (admin box, agent web boxes; not on the LB). It copies
  `genx-sso/glogin.php` and `gprepend.php` into `/var/www/html/vicidial/`, adds one `auto_prepend_file` line to the
  php-fpm pool, writes `/etc/genx/portal-url` (`--portal-url`), reloads php-fpm and smoke-tests (`glogin.php` 200,
  `admin.php` 302 for a browser, 401 for a client without `Accept: text/html`). It refuses when another
  `auto_prepend_file` exists (the GenX overlay's `.user.ini`). `rollback` removes the line and the files.
  `install-agent-lb.sh --sticky` adds the `GXLB` cookie; only needed when admins sign in through the LB name.
- The sign-in page's access probe is `/genx-signin-probe.svg`: HAProxy answers 200 on 443 and 404 on 446, so the
  image loads only once the IP really reaches the agent boxes.
- Role installer settings: `GENX_LB_PRIVATE_IP` (agent boxes: trusted LB IPs), `GENX_PUBLIC_HOST`,
  `GENX_PORTAL_AGENT_URL`, `GENX_PORTAL_ADMIN_URL`, `GENX_SSO` (default `no`), `GENX_PORTAL_URL`.

## genx-orphan-legs.sh

Installed by the role installer on telephony roles as
`/usr/local/sbin/genx-orphan-legs.sh` with `/etc/cron.d/genx-orphan-legs`
(every 2 minutes). Logs frozen agent webphone legs (no RTP received for 45 s,
leg older than 5 minutes, agent not live on that server) to
`/var/log/genx-orphan-legs.log`. Dry-run by default: it hangs legs up only
when `/etc/genx-orphan-legs.enforce` exists. A frozen leg that is a live
agent's only leg is never hung up; it is logged once as `ALERT`. Remove the
cron file to turn it off.
