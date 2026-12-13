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
