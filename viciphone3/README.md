# ViciPhone 3 (local copy)

Source: https://github.com/vicimikec/ViciPhone v3.0 (SIP.js 0.20.1), licensed
AGPL-3.0. This tree is that release plus one GenX patch in
`js/vici_phone.js`:

- `pagehide` / `beforeunload` / `unload` run `genxTeardown`, which sends BYE
  for the active session and un-REGISTERs, so closing or reloading the agent
  tab does not leave a conference leg behind on the dialer.
- `GENX_RECONNECT = false` (no automatic re-register loop).
- User agent string `VICIphone 3.0.0-genx1`.
- `viciphone.php`: `$debug_access_log = false`.

The role installer copies this directory to `/var/www/html/agc/viciphone3/`
on web roles. It needs `rtcp_mux=yes` in the phone's conf template (the
WEBRTC template the installer writes has it).
