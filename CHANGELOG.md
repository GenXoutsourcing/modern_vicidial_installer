# Changelog

Version = `genx-ui/package.json` (shown in the Mission Control strip and on
the sign-in page). Tag releases as `v<version>` on this repo.

## Planned (not yet started)

- **Agent Guidance — interactive decision trees** (Yonyx-class guided call
  scripts, native): design spec in
  `genx-ui/docs/future/agent-guidance-decision-trees.md`. No code yet.

## Unreleased

- **Local ViciPhone 3 instead of the hosted phone.** The hosted
  `phone.viciphone.com` phone (1.0-rc1, SIP.js 0.7.8) sends no BYE and no
  un-REGISTER when the agent tab closes or reloads, which leaves orphan
  conference legs on the dialers. The repo now carries `viciphone3/`
  (upstream ViciPhone v3.0, SIP.js 0.20.1, AGPL-3, plus the GenX teardown
  patch; see `viciphone3/README.md`). The role installer copies it to
  `/var/www/html/agc/viciphone3/` on every web role and sets
  `system_settings.webphone_url` to
  `https://<web FQDN>/agc/viciphone3/viciphone.php` when the value is unset
  or still the hosted default; any other value is kept. Set `WEBPHONE_URL`
  to the load-balancer URL when agents come in through one. A primary with
  no web role keeps the hosted phone until a web box joins.
  `vicidial-enable-webrtc.sh` follows the same rule and no longer
  overwrites an operator's URL. Running on the Quintessa cluster since
  2026-12-13 (login, reload and tab-close checked by hand); the installer
  path itself has not been run on a fresh box yet.
- **Frozen webphone leg watcher on dialers** (`tools/genx-orphan-legs.sh`,
  `/etc/cron.d/genx-orphan-legs`, every 2 minutes). It looks for webphone
  legs with no RTP received over 45 s and older than 5 minutes whose agent
  is not live on that server (or that are a duplicate of a working leg).
  It only logs to `/var/log/genx-orphan-legs.log` until
  `/etc/genx-orphan-legs.enforce` exists; the installer never creates that
  file. Agents whose `vicidial_live_agents` row is older than 120 s count
  as not live (stock VICIdial keeps a PAUSED row for a vanished agent until
  the nightly reset). The hang-up path has not been exercised on a live
  cluster yet.
- **WEBRTC template `qualifyfreq` 600 → 30**, so a webphone that vanishes is
  marked UNREACHABLE in about 30 s instead of 10 minutes. New installs get
  it; a re-run on the primary DB updates the template, and the dialers pick
  it up at their next conf rebuild (`servers.rebuild_conf_files='Y'`).
- **httpd waits for the network at boot (AlmaLinux 9.9).** After a reboot,
  443 served Apache's self-signed `localhost.crt` (the ssl.conf
  `_default_:443` vhost) instead of the Let's Encrypt vhost, until an
  `apachectl graceful`. httpd was starting about 2.6 s into boot, before
  `network-online.target`. The installers now write
  `/etc/systemd/system/httpd.service.d/10-network-online.conf`
  (`Wants=`/`After=network-online.target`) and run `systemctl
  daemon-reload`, for every role (all of them install and enable httpd).
  It is idempotent: an unchanged drop-in is left alone. Verified by hand on
  one 9.9 express box (httpd at about 12.9 s, LE cert served after a clean
  reboot). Existing boxes are unchanged until the installer is re-run, or
  the drop-in is added by hand. The legacy `vicidial_alma9_installer.sh`
  and `vicidial-main-82.sh` get the same helper, called right after their
  httpd install.
- **DynPortal (port 446) security hardening**, ported from the GenX Switch V1
  login review (`assets/dynportal.zip`, `assets/firewall.zip`,
  `viciportal-ssl.conf`, new `tools/install-dynportal.sh` used by the role,
  express and main-82 installers). Reaches a box only when the installer (or
  `tools/install-dynportal.sh`) is run there; existing boxes are unchanged.
  - **No shell in the password check.** The bcrypt check ran
    `exec("perl pwcheck.pl $pass ...")` with the raw password: an
    unauthenticated command injection on the public port once
    `pass_hash_enabled=1`. It now uses `proc_open` with an argv array and
    the password on stdin.
  - **A portal login no longer opens every port.** `trusted.xml` drops the
    `dynamic` and `dynamiclist` sources, so a validated IP gets https (443)
    plus what the public zone already opens (446, WSS 8089, RTP), not SSH,
    MySQL or SIP. **Behaviour change:** remote SIP/IAX desk phones or
    softphones that relied only on a portal login lose 5060/4569; add those
    IPs to ViciWhite.
  - **Lockout.** `failed_login_count` is reset on a successful portal login
    (it never was, so five failures locked a user out of the portal for
    good) and a locked account is told so. New fail2ban jail `genx-portal`:
    10 failures in 10 minutes bans the IP from 443/446 for an hour; private
    ranges, the management IPs and whitelisted IPs are never banned.
    `GENX_PORTAL_FAIL2BAN=no` skips it.
  - Input from POST only (`?login=2` no longer shows "validated"), password
    is case-sensitive (user IDs are not), API-only users cannot whitelist an
    IP, no `sleep()`, no local `ipset` shell call, no debug file, a DB
    error shows a generic 503. Each outcome goes to syslog (`genx-portal`,
    never the password).
  - Docroot is `root:root` 0644/0755 and no longer holds the source zip or
    stock leftovers; the 446 vhost serves only `/` and `/valid8.php`
    (everything else is 403); the plaintext `:81` vhost is removed;
    `ServerTokens Prod` and `expose_php=Off`.
  - Redirect countdown is 10 s (was 30) with a "Continue to sign in" link;
    the default redirect is off until the installer sets it (it pointed at a
    placeholder domain).
  - Not ported: the webphone-port (8089) gate.

- **One-link sign-in** (stacks on the DynPortal hardening above; ported from GenX
  Switch V1). The :446 portal gets a GenX Contact Center sign-in page
  (`dynportal-genx/index.php` + `signin.php`): agent/admin, user and password, then it
  waits until the firewall admits the IP and sends the user to the real sign-in.
  With the **single sign-on** below the password is typed once; without it (or with the
  GenX modern UI) the target asks for it again.
  - **Single sign-on for the stock pages** (`genx-sso/glogin.php` + login shim `gprepend.php`,
    `tools/install-genx-sso.sh install|check|rollback`; role installer `GENX_SSO=yes`, default
    `no`, with `GENX_PORTAL_URL`; with a portal URL the role installer no longer opens 446 on that box, see `GENX_PUBLIC_446`). The portal posts the credentials once to `glogin.php`;
    admins get a session that replaces the browser's Basic-auth box on `/vicidial/`, agents
    get the campaign picker and one POST to `/agc/vicidial.php`. API clients with their own
    Basic credentials are untouched. One php-fpm `auto_prepend_file` line; `rollback`
    restores stock sign-in. `install-agent-lb.sh --sticky` (cookie `GXLB`) for admins who
    sign in through the LB name.
  - Role installer: writes the hand-off targets (`inc/genx-signin.inc.php`; `INSTALL_GENX_UI`
    picks `/genx/...` or the classic pages; `GENX_PORTAL_AGENT_URL`/`GENX_PORTAL_ADMIN_URL`
    override), and `GENX_LB_PRIVATE_IP` writes mod_remoteip for agent boxes behind an LB.
    `viciportal-ssl.conf` serves `index.php`/`signin.php` next to `valid8.php`.
  - New `tools/install-agent-lb.sh` (renders the Quintessa agent LB's HAProxy config;
    `--local-portal`, `--login-fqdn <fqdn>` = the login name, a parameter; `--render` needs no
    root), `tools/install-lb-portal.sh` (portal on the LB, firewall zone `genxwl` with 443 -> 446
    for non-whitelisted IPs, check, rollbacks; with `--login-fqdn` the portal answers on the login name only; the firewall step and its rollback refill the whitelist ipsets with VB-firewall right after the firewalld reload) and `tools/test-install-agent-lb.sh`.
    Runbook for an existing cluster (Quintessa worked example): README, "One-link sign-in".
  - Not run on a server: no real install, and no `php -l` (no PHP on the build PC). Nothing
    reaches an existing box until someone runs the tools there.

- **Role installer: non-dialers get no balance dialing.** Servers without the
  telephony role (primary DB, replicas, web, LB, api, archive) are now
  registered with `vicidial_balance_active='N'`, `max_vicidial_trunks=0`,
  `outbound_calls_per_second=0`, in both `join_register_server()` and
  `apply_vicidial_database_defaults()`. Telephony keeps Y/125/10.
  `active_asterisk_server='Y'` stays on every role for the AST_update
  heartbeat. Previously every role got Y/125/10 and had to be fixed by hand.

- **Role installer: private-network clusters** (for the Quintessa 15-server
  build, not yet run on a server). `VICIDIAL_SERVER_IP` sets the address used
  as `servers.server_ip` (conferences, phones, astguiclient.conf, IAX peers,
  ViciWhite) instead of the first `hostname -I` address. It must exist on a
  local interface. `VICIDIAL_EXTERNAL_IP` (already read, until now only stored
  in the `vicibox` table) now also feeds PJSIP `external_media_address` /
  `external_signaling_address`. When the two differ, the server's row gets
  `external_server_ip` = public IP and `external_web_socket_url` =
  `web_socket_url`, and the public IP is added to ViciWhite. Unset = old
  behaviour. Joins: answer the DB-host prompt with the primary's private IP.
  `phones.use_external_server_ip` stays `N`.

- **Role installer: three cluster-build fixes** (found reviewing the Fusco
  5-server build, not yet run on a server):
  - A NEW-system (primary DB) install now asks up front which SVN revision to
    build (Enter = latest trunk; `VICIDIAL_SVN_REV` pre-fills the answer). Before,
    only joins did, so a primary always got trunk HEAD and there was no way to
    build a cluster on a chosen revision (e.g. to match the schema of a
    database migrated in afterwards). Unset = trunk HEAD as before.
  - The `confcron` AMI secret is this server's `servers.ASTmgrSECRET`
    (`ASTMGR_SECRET` env override, stock `1234` fallback), not the cron DB
    password. The conference updater logs in with ASTmgrSECRET, so every build
    with a non-default DB password failed that AMI login once a minute.
  - A replication slave gets `read_only = 1` in `/etc/my.cnf`. Replication
    threads, root and temporary tables are unaffected.

- **Cluster joins pin the SVN revision the cluster actually runs** (role
  installer). Order of truth: `VICIDIAL_SVN_REV` env override, then
  `system_settings.svn_version`, then the most common `servers.svn_revision`
  among active servers (install.pl writes that on every box, so it survives a
  database migrated in from another cluster, where `system_settings` carries
  the old cluster's blank value). A join now refuses to run instead of silently
  checking out trunk HEAD when nothing is known, and prints the one-line
  `UPDATE system_settings` to record the revision when it is blank. Found on
  WickedGoodLeads 2026-11-05: three telephony joins got r4037 against a
  1745-schema cluster whose servers run r4032.
- **Conference-range template on join** prefers a server that actually has
  `conferences` rows and runs Asterisk. Ordering by `vicidial_confbridges`
  count alone ties on every server (300 each) and the tie could pick the
  DB/admin host, which has no `conferences` rows - two WickedGoodLeads joins
  came up with zero conference rooms.
- **Web root redirect no longer breaks the dynportal**: the `genx-root-redirect.conf`
  written by both AlmaLinux installers and by `install-genx-ui.sh` used a
  server-level `RedirectMatch 302 ^/$`, which Apache inherits into every vhost.
  The whitelisting portal on :81/:446 (DocumentRoot `/var/www/vhosts/dynportal`)
  therefore answered `/` with a 302 to `/vicidial/welcome.php` (404 there) or to
  `/genx/`, so nobody who did not know to type `/valid8.php` could whitelist
  themselves. The redirect is now scoped inside `<Directory "/var/www/html">`.
  Existing boxes: rewrite the conf the same way and `systemctl reload httpd`.

- **Audio store sync: cron mail + music-on-hold reload every 15 minutes**: stock
  `classAudioFile.php` has a space before `<?php` and a blank line after `?>`, so
  `audio_store.php?action=LIST` starts with a stray space-plus-CRLF line; stock
  `ADMIN_audio_store_sync.pl` treats it as a file with an empty name, wgets it
  onto `/var/lib/asterisk/sounds/` ("Is a directory" mail per run) and counts it
  as a new download, forcing a MOH rebuild and `res_musiconhold` reload each run.
  New idempotent `tools/patch-audio-store-sync.sh` fixes both files; both
  AlmaLinux installers call it after `install.pl`. Re-run it after any VICIdial
  upgrade. Found on ahbgvici 2026-11-05 (551 mails, 335 MOH reloads in 6 days).

- **Native web lead-loader permissions**: active AlmaLinux installers repair only
  root-owned mode-0700 directories under the two local Perl library roots to
  0755, restore the native sheet2tab.pl executable mode, and require an actual
  synthetic CSV conversion as Apache before completion. Module file contents
  and modes are preserved. The role installer checks web roles only; no leads
  are imported by this check. This catches installs launched with umask 077.

- **PHP2Shell security gate**: all three active AlmaLinux installers refresh PHP
  package metadata, install FPM explicitly, upgrade installed PHP packages together,
  and require matching PHP 8.2.35-or-newer 8.2 core packages and CLI/FPM binaries.
  Missing, vulnerable, mixed or unsupported versions stop installation. The gate
  runs again before completion/reboot. Existing servers require a separate update.

- **Port-446 HTTPS upgrade**: the shared TLS portal template redirects
  plain HTTP requests rejected by mod_ssl to the canonical HTTPS
  `:446/valid8.php` login using its local error handler. The destination
  uses the configured domain, not an untrusted Host header. Existing HTTPS
  portal authentication and certificate verification remain unchanged.

- **Dynamic portal directory permissions**: all three active AlmaLinux
  installers explicitly create or repair `/var/www/vhosts` and
  `/var/www/vhosts/dynportal` as mode `0755`. A caller's restrictive `umask 077`
  previously left these parent directories root-only, causing Apache
  `AH00035` errors and HTTPS 403 responses on the port-446 portal. This
  change preserves file permissions, authentication and TLS settings.

- **rc.local no longer force-starts a disabled httpd**: every installer wrote
  an unconditional `systemctl start httpd.service` into rc.local, which
  overrides `systemctl disable httpd`. On an HAProxy agent load balancer
  (httpd disabled, HAProxy owns 80/443/446) Apache won the race at boot,
  HAProxy failed to bind, and the LB silently served the agent screen itself
  with no load balancing. Found on the MeetingsTech c1 reboot test. rc.local
  now starts httpd only when the unit is enabled, so every normal role is
  unchanged.

- **AlmaLinux 9 filesystem reboot preflight**: fresh servers now check the
  mounted root filesystem for the ext4 `orphan_file` feature before updates,
  installer work, or reboot. The README preparation flow clones and runs the
  checker before `dnf update`, regenerates every initramfs afterward, runs the
  checker again, and leaves reboot as an explicit final action. All active
  installers fail closed with rescue-mode recovery instructions instead of
  allowing AlmaLinux 9's older initramfs `e2fsck` to strand a healthy RAID at
  `systemd-fsck-root`. The detector also rejects `FEATURE_C12`, the name older
  `tune2fs` versions use for `orphan_file`, and any other unknown `FEATURE_*`
  token so an unrecognized ext4 feature cannot incorrectly pass the check.

- **Role installs: non-telephony boxes kept a stale heartbeat and had no
  keepalive cron**: the `ADMIN_keepalive_ALL.pl` cron line was only written
  when the box was DB-primary or telephony, so a Web/Slave/Archive-only server
  got no cron entry at all — `VARactive_keepalives` was inert there and editing
  it did nothing until the line was added by hand. Those boxes also had no
  `AST_update.pl` (keepalive flag `1`), so `server_updater.last_update` was
  maintained only by `genx-server-stats.pl` on a 4s loop and the admin Reports
  server list showed them 0-4s behind the dialers (worst case ~8s, against a
  10s RED threshold). Every role now gets the keepalive cron and flag `1`,
  Asterisk starts on every role via `rc.local` (deliberately without the
  telephony-only `AST_reset_mysql_vars`/dahdi/ip_relay steps, which would wipe
  live cluster state from a box that places no calls), `active_asterisk_server`
  is `Y` on every role, and `genx-server-stats.pl` re-touches every 1s instead
  of 4s as a fallback for boxes where Asterisk is down. `active_agent_login_server`
  stays telephony-only — the phones-alias load balancer filters on it, so only
  real dialers should be selectable as an agent's phone server.

- **Firewall: webphone WSS port 8089 stays open**: all three installers were
  removing `8089/tcp` from the public zone, while the whitelist rich rules in
  the bundled `firewall.zip` `public.xml` grant whitelisted ipsets only the
  firewalld `https` service (443/tcp). A client whitelisted via ViciWhite or
  the DynPortal could load the agent screen but every webphone failed to
  register; only the hardcoded management IPs (full accept) were unaffected.
  The scripts now `--add-port=8089/tcp` instead.
- **Manager dashboard cleanup**: the QA & Recording Review dashboard panel is
  suppressed in the production build while QA/Recordings navigation remains
  available to groups with recording access.
- **User and phone provisioning**: individual and bulk user creation can
  auto-provision a native `phones_alias` login plus one generated phone row per
  active calling/Asterisk server. New user passwords default to `123456` with
  `force_change_password='Y'`; phone/SIP secrets are generated per phone row.
- **VICIdial-style phone aliases**: agent login resolves a `phones_alias`
  login to an active member phone and load-balances by current live-agent load,
  with alias order as the tie-break.
- **Security hardening**: admin/agent sessions periodically revalidate current
  user, group, force-password, and phone state; recordings endpoints require
  `access_recordings`; campaign-script previews render in sandboxed frames; and
  server error logs avoid full query strings.
- **Overlay remediation sync**: installer now writes `GENX_UI_PUBLIC_HOST`,
  emits Apache Host/header/security gates for `/genx` and `/genxapi`, and
  deploys the hardened app/API source from the ViciBox clone remediation.
- **API secret handling**: `/genxapi/api.php` rejects `pass`/`api_key` in GET
  query strings and supports `X-GenX-API-Key` / `Authorization: Bearer`.
- **Load-test safety**: `tools/loadtest/setup.sh` now requires
  `ALLOW_GENX_LOADTEST=YES` before writing live fixtures or publishing
  `sink.php`.

## v1.0.0-rc.1 — 2026-07-13

First release candidate. Validated by a full from-scratch five-server
cluster rebuild (AlmaLinux 9.8: DB primary, replication slave, archive,
web/GenX, telephony) with zero-error installs, followed by an acceptance
pass, a 21M-call scale seed, and a per-role UI walkthrough with zero
console errors.

### Highlights since the last stable baseline

- **Role hierarchy, seeded at install**: SUPERADMIN (GenX technicians),
  ADMIN (highest client role, group-enforced floor-manager template),
  SUPERVISORS and QC (reports-only), AGENTS (agent screen only), APIUSERS
  (API service accounts). Group flag templates re-stamp on every user save.
- **Unified sign-in page**: one login for every account; agent-only groups
  get the campaign/phone step in place, admin groups go to Mission Control,
  SuperAdmins choose. Per-group `ui_access` routing enforced server-side.
- **Forced first-login password change**: accounts bootstrap as `1234` and
  must set a real password (8-30 chars) at first login in either UI; the
  stock `force_change_password` flag is shared with legacy admin.php so
  whichever UI is hit first prompts and the other never asks.
- **Client-admin API key management**: ADMIN-level users can mint/revoke
  keys on API service accounts; key auth for the GenX API (`/genxapi/`).
- **Archive-aware reporting**: every report family spans live + `_archive`
  tables transparently; nightly retention crons ship with the installer.
- **Custom Report Matrix** with saved reports and stock automated-report
  email scheduling.
- **Campaign page rework**: pill-modalized Detail page, count-tile campaign
  tools, stacked report modals, per-list toggles with status breakdowns.
- **Performance at scale**: shared lead-count cache (one 60s scan for all
  sessions), replica read routing for reports/dashboards/catalog, PK-ordered
  recordings catalog. Replica load ~0.3 under a 21M-call dataset.
- **Installer hardening from the rebuild**: keyless-table seed guards
  (user groups, pause codes), audio store on role-split clusters, release
  prune fix, 120s report proxy timeout, legacy admin.php PHP 8 fix,
  first-login wizard cleared on GenX installs.

### Known gaps (tracked for v1.0.0)

- Outbound report email needs an SMTP smarthost on the voicemail server.
- Agent console does not yet fire campaign start/dispo/no-agent URLs.
- User guide screenshots refresh pending.
