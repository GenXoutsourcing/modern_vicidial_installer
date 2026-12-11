<?php
# GenX Contact Center login shim (php-fpm auto_prepend_file, installed by tools/install-genx-sso.sh).
# Ported from GenX Switch V1 (gprepend.php), login part only. It lets one sign-in (glogin.php, or the one-link
# portal handing over to it) open the stock VICIdial admin pages without the browser's Basic-auth box:
#   - /vicidial/* pages that use Basic auth: a valid gxs session supplies PHP_AUTH_USER/PHP_AUTH_PW to stock, which
#     still checks them on every request (user_authorization). No session: a browser is sent to glogin.php;
#     anything that sends its own Basic credentials (API clients, scripts) is passed through untouched.
#   - /agc/vicidial.php opened with a plain GET (bookmark, "log in again" after logout): sent to the sign-in portal,
#     but only when one is configured (/etc/genx/portal-url). Without it the stock agent form stays: behind a load
#     balancer without sticky sessions a redirect to glogin.php on "this" box could land on another box. Requests
#     without "Accept: text/html" (the LB health check) and every POST are untouched.
# The session keeps the username and an AES-256-GCM encrypted copy of the password typed at sign-in; the key is only
# in the browser's gxk cookie. Neither the session file nor the cookie alone yields the password.
if (PHP_SAPI === 'cli') return;
# A direct request for this file would prepend it to itself ("Cannot redeclare"): answer 404 first.
if (($gx_f = realpath($_SERVER['SCRIPT_FILENAME'] ?? '')) !== false && $gx_f === __FILE__) { http_response_code(404); exit; }

# The one-link sign-in portal of this install: /etc/genx/portal-url = one https URL (tools/install-genx-sso.sh
# --portal-url, e.g. https://login.example.com/). Missing, empty or not a plain https URL = none.
function gx_portal_raw() {
    static $u = null;
    if ($u !== null) return $u;
    $u = ''; $f = '/etc/genx/portal-url';
    $v = @is_file($f) ? trim((string) @file_get_contents($f, false, null, 0, 600)) : '';
    if ($v !== '' && strlen($v) <= 500
        && preg_match('#^https://[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+(?::[0-9]{1,5})?(/[A-Za-z0-9._~/%-]*)?(\?[A-Za-z0-9._~=&%-]*)?$#', $v)) $u = $v;
    return $u;
}
# The portal to send a browser to, or '' when there is none or it is this very host:port (no redirect loop).
function gx_portal_url() {
    $v = gx_portal_raw();
    if ($v === '' || !preg_match('#^https://([A-Za-z0-9.-]+)(?::([0-9]{1,5}))?#', $v, $m)) return '';
    $hp = strtolower((string) ($_SERVER['HTTP_HOST'] ?? ''));
    if ($hp !== '' && strpos($hp, ':') === false) $hp .= ':443';
    if (strtolower($m[1]) . ':' . ((isset($m[2]) && $m[2] !== '') ? $m[2] : '443') === $hp) return '';
    return $v;
}
function gx_cookie_opts($expires = 0) {
    return array('expires' => $expires, 'path' => '/vicidial/', 'secure' => true, 'httponly' => true, 'samesite' => 'Strict');
}
function gx_session_params() {
    session_name('gxs');
    session_set_cookie_params(array('lifetime' => 0, 'path' => '/vicidial/', 'secure' => true, 'httponly' => true, 'samesite' => 'Strict'));
}
# The password typed at sign-in: session blob (iv 12 + tag 16 + ciphertext, base64) decrypted with the gxk cookie key.
function gx_pw_from_cookie($blob) {
    $k = $_COOKIE['gxk'] ?? '';
    if (!is_string($blob) || $blob === '' || !is_string($k) || $k === '') return null;
    $k = base64_decode(strtr($k, '-_', '+/'), true); $b = base64_decode($blob, true);
    if ($k === false || strlen($k) !== 32 || $b === false || strlen($b) < 29) return null;
    $p = openssl_decrypt(substr($b, 28), 'aes-256-gcm', $k, OPENSSL_RAW_DATA, substr($b, 0, 12), substr($b, 12, 16));
    return (is_string($p) && $p !== '') ? $p : null;
}
# A gxs session only ever stands for an active, admin-level (>= 7), non-API account: an account demoted or disabled
# after sign-in loses the session on its next request. Returns the password for stock, or null.
function gx_pw_for($u, $blob) {
    $pw = null;
    try {
        $link = null;
        require __DIR__ . '/dbconnect_mysqli.php';   # function scope: no variable leaks into VICIdial
        if ($link) {
            $st = mysqli_prepare($link, "SELECT user FROM vicidial_users WHERE user=? AND active='Y' AND user_level>=7 AND api_only_user<>'1' LIMIT 1");
            mysqli_stmt_bind_param($st, 's', $u); mysqli_stmt_execute($st); mysqli_stmt_bind_result($st, $found);
            if (mysqli_stmt_fetch($st)) $pw = gx_pw_from_cookie($blob);
            mysqli_stmt_close($st);
        }
    } catch (Throwable $e) { $pw = null; }
    return $pw;
}
# Authenticated pages are never stored (Back after Logout must not show the last admin page from the browser cache).
function gx_no_store() {
    if (headers_sent()) return;
    header('Cache-Control: no-store, private'); header('Pragma: no-cache'); header('Expires: 0');
}
# Runs as the response headers go out. $session: the gxs session supplied the credentials, so a stock Basic-auth
# challenge means the stored sign-in no longer works (password changed, account locked): back to the sign-in page.
function gx_auth_headers($session) {
    if ($session) foreach (headers_list() as $h) if (stripos($h, 'WWW-Authenticate:') === 0) {
        header_remove('WWW-Authenticate'); header('Location: /vicidial/glogin.php?bad=1', true, 302); break;
    }
    header_remove('Last-Modified'); header_remove('ETag');
    header('Cache-Control: no-store, private'); header('Pragma: no-cache'); header('Expires: 0');
}

$gx_script = (string) ($_SERVER['SCRIPT_NAME'] ?? '');
$gx_method = (string) ($_SERVER['REQUEST_METHOD'] ?? '');
$gx_html = stripos((string) ($_SERVER['HTTP_ACCEPT'] ?? ''), 'text/html') !== false;

# Agent screen opened without credentials (bookmark, "log in again" after LOGOUT): the sign-in portal when this
# install has one; otherwise the stock form (see the header).
if ($gx_script === '/agc/vicidial.php' && $gx_method === 'GET' && $gx_html
    && (($_GET['relogin'] ?? '') === 'YES' || (!isset($_GET['VD_login']) && !isset($_GET['VD_pass']) && !isset($_GET['phone_login']) && !isset($_GET['phone_pass'])))
    && ($gx_pu = gx_portal_url()) !== '') {
    header('Cache-Control: no-store');
    header('Location: ' . $gx_pu, true, 302); exit;
}
if (strpos($gx_script, '/vicidial/') !== 0) return;   # /vicidial/ only: never touch /agc, the portal or anything else

# gxs/gxk are SameSite=Strict, so a top-level GET from another site (a link in an email) arrives without them and
# session_start() would issue a NEW gxs that signs out every other tab. Answer such a navigation with a same-origin
# reload: the reload is same-site, so the browser sends the cookies. No loop: the reload is never "cross-site".
if ($gx_method === 'GET' && !isset($_COOKIE['gxs'])
    && ($_SERVER['HTTP_SEC_FETCH_SITE'] ?? '') === 'cross-site' && ($_SERVER['HTTP_SEC_FETCH_MODE'] ?? '') === 'navigate'
    && ($_SERVER['HTTP_SEC_FETCH_DEST'] ?? '') === 'document') {
    header('Cache-Control: no-store'); header('Content-Type: text/html; charset=utf-8');
    echo '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="robots" content="noindex"><meta http-equiv="refresh" content="0"><title>GenX Contact Center</title></head><body></body></html>';
    exit;
}
# VICIdial's own LOGOUT calls admin.php?force_logout=1 (a Basic-auth cache flush): also end our session.
if (isset($_GET['force_logout']) || isset($_POST['force_logout'])) {
    gx_session_params();
    @session_start(); $_SESSION = array(); @session_destroy();
    setcookie('gxs', '', gx_cookie_opts(1));
    setcookie('gxk', '', gx_cookie_opts(1));
    unset($_COOKIE['gxs'], $_COOKIE['gxk']);
}
# Scripts that never use Basic auth (or bring their own check) stay untouched.
if (in_array(basename($gx_script), array('glogin.php','welcome.php','non_agent_api.php','api.php','vdremote.php',
  'adminCORS.php','admin_listloader_third_gen.php','AST_admin_report.php','chart_button.php','classAudioFile.php','class.Diff.php',
  'closer-fronter_popup2.php','closer-fronter_popup.php','dbconnect_mysqli.php','dbconnect.php','DNCcom_inbound_filter.php','functions.php',
  'listloader.php','log_test.php','new_manager_chat_form.php','options-example.php','qc_api.php','QM_live_monitor.php',
  'recording_lookup_DIRECT.php','recording_lookup.php','screen_colors.php','TCPAlitigatorlist_inbound_filter.php','vicidial_stylesheet.php',
  'vicidial_whiteboard_functions_mobile.php','vicidial_whiteboard_functions.php','vtiger_phone_match.php','vtiger_search.php','vtiger_user.php',
  'web_form_forward.php','welcome_demo.php','welcome_languages.php','xml_rpc_audio_server_vicidial.php'), true)) return;
# A caller with its own Basic credentials (API client, script, a browser that already answered the box): stock decides.
if (!empty($_SERVER['PHP_AUTH_USER']) || !empty($_SERVER['HTTP_AUTHORIZATION']) || !empty($_SERVER['REDIRECT_HTTP_AUTHORIZATION'])) {
    gx_no_store(); header_register_callback(function () { gx_auth_headers(false); });
    return;
}
gx_session_params();
@session_start(array('read_and_close' => true));
$gx_u = (string) ($_SESSION['gx_u'] ?? '');
$gx_t = (int) ($_SESSION['gx_t'] ?? 0); $gx_a = (int) ($_SESSION['gx_a'] ?? 0);
# 8 h absolute, 2 h idle (the same limits glogin.php uses).
if ($gx_u !== '' && (time() - $gx_t) < 28800 && (time() - $gx_a) < 7200 && ($gx_pw = gx_pw_for($gx_u, $_SESSION['gx_pc'] ?? null)) !== null) {
    $_SERVER['PHP_AUTH_USER'] = $gx_u; $_SERVER['PHP_AUTH_PW'] = $gx_pw;
    unset($gx_pw);
    gx_no_store();
    header_register_callback(function () { gx_auth_headers(true); });
    # idle timer refresh: the session was opened read-only above, so reopen to write only when > 60 s stale
    if (time() - $gx_a > 60) { @session_start(); $_SESSION['gx_a'] = time(); session_write_close(); }
    return;
}
if ($gx_method === 'GET' && $gx_html) {
    header('Cache-Control: no-store');
    header('Location: /vicidial/glogin.php?next=' . rawurlencode((string) ($_SERVER['REQUEST_URI'] ?? '/vicidial/admin.php')), true, 302);
    exit;
}
# Anything else without a session (XHR, POST, tools): stock answers with its own Basic-auth challenge.
