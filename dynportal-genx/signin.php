<?php
# signin.php - GenX Contact Center one-link sign-in, step 1 (DynPortal vhost :446). Ported from GenX Switch V1 W53.
# JSON endpoint behind index.php. Checks the user exactly like valid8.php (validate_pw: active, not API-only, level,
# failure limit, fail2ban genx-portal lines), writes the same VICIBOX row valid8.php writes for this client IP (so the
# VB-firewall cron opens 443 for it within ~10 s), and answers where the browser goes next and what it must probe.
# The password is never echoed back, logged or stored. valid8.php is unchanged and still works.

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');

function gx_out($code, $a) { http_response_code($code); echo json_encode($a, JSON_UNESCAPED_SLASHES); exit; }

# POST from our own page only: the custom header forces a CORS preflight that a foreign origin never passes.
if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST' || ($_SERVER['HTTP_X_GENX_PORTAL'] ?? '') !== '1') {
    gx_out(405, array('ok' => false, 'msg' => 'Use the sign-in page.'));
}
$sfs = $_SERVER['HTTP_SEC_FETCH_SITE'] ?? '';
if ($sfs !== '' && $sfs !== 'same-origin') { gx_out(403, array('ok' => false, 'msg' => 'Use the sign-in page.')); }

require_once __DIR__ . '/inc/defaults.inc.php';
require_once __DIR__ . '/inc/dbconnect.inc.php';
require_once __DIR__ . '/inc/functions.inc.php';
if (!function_exists('validate_pw') || !function_exists('logvalidip') || !function_exists('portal_authlog')) {
    # The hardened portal (assets/dynportal.zip of this repo) is required: the stock one has no fail2ban lines.
    gx_out(503, array('ok' => false, 'msg' => 'Sign-in is not available on this server yet. Contact your administrator.'));
}
# Targets written by the role installer (write_genx_signin_targets) or tools/install-lb-portal.sh.
if (is_file(__DIR__ . '/inc/genx-signin.inc.php')) { include __DIR__ . '/inc/genx-signin.inc.php'; }

# Client IP: REMOTE_ADDR. On an agent LB, mod_remoteip (/etc/httpd/conf.d/genx-remoteip.conf) has already replaced it
# with the X-Forwarded-For address when, and only when, the request came from a trusted proxy (HAProxy on 127.0.0.1).
# PHP never reads X-Forwarded-For itself. If REMOTE_ADDR is still a trusted proxy, the real client is unknown: no row.
$remoteip = (string) ($_SERVER['REMOTE_ADDR'] ?? '');
function gx_trusted_proxies() {
    $f = '/etc/httpd/conf.d/genx-remoteip.conf'; $out = array();
    if (is_readable($f)) {
        foreach (file($f, FILE_IGNORE_NEW_LINES) as $l) {
            if (preg_match('/^\s*RemoteIP(?:Internal|Trusted)Proxy\s+(.+)$/i', $l, $m)) {
                foreach (preg_split('/\s+/', trim($m[1])) as $ip) { if ($ip !== '') $out[] = $ip; }
            }
        }
    }
    return $out;
}

function gx_base_of($url) {
    return preg_match('#^(https://[A-Za-z0-9.-]+(?::\d+)?)/#', (string) $url, $m) ? $m[1] : '';
}
function gx_host_of($url) {
    return preg_match('#^https://([A-Za-z0-9.-]+)(?::\d+)?/#', (string) $url, $m) ? strtolower($m[1]) : '';
}
$url_re = '#^https://[A-Za-z0-9.-]+(?::\d+)?/[A-Za-z0-9._/-]*(\?[A-Za-z0-9=&_-]*)?$#';

# Where each role signs in. Fallback (no genx-signin.inc.php): both go to valid8's redirect URL.
$agent_url = isset($GENX_SIGNIN_AGENT_URL) ? (string) $GENX_SIGNIN_AGENT_URL : '';
$admin_url = isset($GENX_SIGNIN_ADMIN_URL) ? (string) $GENX_SIGNIN_ADMIN_URL : '';
if ($agent_url === '' && $admin_url === '' && isset($PORTAL_redirecturl) && $PORTAL_redirecturl !== 'X') {
    $agent_url = $admin_url = (string) $PORTAL_redirecturl;
}
if ($agent_url !== '' && !preg_match($url_re, $agent_url)) $agent_url = '';
if ($admin_url !== '' && !preg_match($url_re, $admin_url)) $admin_url = '';
# Agent LB (tools/install-lb-portal.sh): the LB host answers the 443 probe image itself (HAProxy, fe_agent_https), and
# the portal answers 404 for it, so the image loads only once this IP reaches the real 443. Other hosts: a no-cors
# fetch is enough (443 is closed for this IP until the VB-firewall cron allows it).
$lb_host = isset($GENX_SIGNIN_LB_HOST) ? strtolower((string) $GENX_SIGNIN_LB_HOST) : '';
$probe_path = isset($GENX_SIGNIN_PROBE_PATH) ? (string) $GENX_SIGNIN_PROBE_PATH : '';
if (!preg_match('#^/[A-Za-z0-9._-]+\.svg$#', $probe_path)) $probe_path = '';

$login = getpostvar('user');
$pass = getpostvar('pass');
$mode = (getpostvar('mode') === 'admin') ? 'admin' : 'agent';
$usergroup = '';
$ok = false;
try {
    $ok = validate_pw($login, $pass);   # same checks and side effects as valid8.php (counter, syslog for fail2ban)
} catch (Throwable $e) {
    gx_out(503, array('ok' => false, 'msg' => 'Sign-in is not available right now. Try again in a minute.'));
}
unset($pass);
if (!$ok) {
    $locked = false;
    if ($login !== '' && strlen($login) <= 100) {
        try {
            $lim = ($PORTAL_unsuccessfullimit < 1) ? 999 : intval($PORTAL_unsuccessfullimit);
            $lk = $dbVICI->prepare("select count(*) from vicidial_users where user=? and active='Y' and failed_login_count>=?;");
            $lk->bind_param('si', $login, $lim); $lk->execute(); $lk->bind_result($n); $lk->fetch(); $lk->close();
            $locked = ($n > 0);
        } catch (Throwable $e) { }
    }
    gx_out(200, array('ok' => false, 'msg' => $locked ? 'Too many failed attempts. Ask your administrator to unlock your account.' : 'Invalid user ID or password.'));
}

# Admin only for level >= 7 (VICIdial admin screens); anyone else goes to the agent sign-in.
$note = '';
$lvl = 0;
try {
    $st = $dbVICI->prepare("select user_level from vicidial_users where user=? limit 1;");
    $st->bind_param('s', $login); $st->execute(); $st->bind_result($lvl); $st->fetch(); $st->close();
} catch (Throwable $e) { }
if ($mode === 'admin' && intval($lvl) < 7) { $mode = 'agent'; $note = 'This account has no administrator access. Opening the agent sign-in.'; }

# The VICIBOX row, exactly as valid8.php writes it (logvalidip). Skipped when this IP already has a LOGIN/VICIBOX row
# from the last 12 h (VB-firewall already lists it; no row spam), and when the IP cannot be whitelisted.
$allowed = 'written';
$proxies = gx_trusted_proxies();
if (!filter_var($remoteip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4) || in_array($remoteip, $proxies, true)) {
    $allowed = 'unknown-ip';
} elseif (!filter_var($remoteip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4 | FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE)) {
    $allowed = 'internal';
} else {
    $fresh = 0;
    try {
        try { $dbVICI->query("SET SESSION max_statement_time=2"); } catch (Throwable $e) { }   # MariaDB: never a long query on the live log
        $fs = $dbVICI->prepare("select count(*) from vicidial_user_log where event_date >= DATE_SUB(NOW(), INTERVAL 12 HOUR) and event in ('LOGIN','VICIBOX') and computer_ip=?;");
        $fs->bind_param('s', $remoteip); $fs->execute(); $fs->bind_result($fresh); $fs->fetch(); $fs->close();
    } catch (Throwable $e) { $fresh = 0; }
    if ($fresh > 0) {
        $allowed = 'fresh';
    } else {
        try { logvalidip($login, $remoteip, $usergroup); } catch (Throwable $e) { $allowed = 'error'; }
    }
}

# What the browser probes before it goes on: the sign-in host (443) and, for agents, the webphone WSS host(s) (8089).
$target = ($mode === 'admin') ? $admin_url : $agent_url;
$probes = array();
if ($target !== '') {
    if ($probe_path !== '' && $lb_host !== '' && gx_host_of($target) === $lb_host) {
        $probes[] = array('name' => 'Sign-in', 'kind' => 'img', 'url' => gx_base_of($target) . $probe_path);
    } else {
        $probes[] = array('name' => 'Sign-in', 'url' => gx_base_of($target) . '/');
    }
}
if ($mode === 'agent' && $target !== '') {
    $wss = array();
    try {
        $q = $dbVICI->prepare("select distinct s.web_socket_url from vicidial_users u join phones p on p.login=u.phone_login join servers s on s.server_ip=p.server_ip where u.user=? and s.web_socket_url like 'wss://%';");
        $q->bind_param('s', $login); $q->execute(); $q->bind_result($w);
        while ($q->fetch()) $wss[] = $w;
        $q->close();
        if (!$wss) {
            $r = $dbVICI->query("select distinct web_socket_url from servers where active_asterisk_server='Y' and active_agent_login_server='Y' and web_socket_url like 'wss://%' limit 8;");
            while ($r && ($row = $r->fetch_row())) $wss[] = $row[0];
        }
    } catch (Throwable $e) { }
    foreach (array_unique($wss) as $w) {
        if (preg_match('#^wss://([A-Za-z0-9.-]+)(:\d+)?(/[A-Za-z0-9._/-]*)?$#', $w, $m)) {
            $probes[] = array('name' => 'Phone', 'url' => 'https://' . $m[1] . ($m[2] ?? '') . (($m[3] ?? '') !== '' ? $m[3] : '/ws'));
        }
    }
}

gx_out(200, array(
    'ok' => true,
    'role' => ($target === '') ? 'none' : $mode,
    'note' => $note,
    'allowed' => $allowed,
    'target' => $target,
    # Single sign-on: glogin.php (tools/install-genx-sso.sh) takes the credentials in one top-level POST from index.php.
    'handoff' => ($target !== '' && preg_match('#/vicidial/glogin\.php(\?|$)#', $target)) ? 'post' : 'get',
    'probes' => $probes,
));
