<?php
# GenX Contact Center single sign-in for the stock VICIdial pages (installed by tools/install-genx-sso.sh, together
# with the login shim gprepend.php). Ported from GenX Switch V1 (glogin.php), with this repo's look.
# Validates with VICIdial's own user_authorization(). Admin (level >= 7, not API-only): a gxs session that the shim
# turns into stock's Basic credentials on every /vicidial/ page. Agent (agent=1, or any non-admin account): a
# campaign picker that posts VD_login/VD_pass once to /agc/vicidial.php on an explicit click; nothing is stored.
# The one-link portal (DynPortal index.php) hands the credentials the person typed there to this page in one
# top-level POST (gx_portal=1), so nobody types them twice: see gx_portal_handoff().
header('X-Frame-Options: DENY');
header('Referrer-Policy: same-origin');
# When this install has a portal (the cluster's login link), that is the one sign-in page for admins and agents: every
# GET of this page goes there (expired session, sign-out, a bookmark). This page then only answers the portal's hand-off
# POST and the campaign picker. The sign-out step below runs first and then goes to the portal too.
if (($_SERVER['REQUEST_METHOD'] ?? '') === 'GET' && !isset($_GET['logout'])
    && function_exists('gx_portal_url') && ($gx_pu = gx_portal_url()) !== '') {
    header('Cache-Control: no-store'); header('Location: ' . $gx_pu, true, 302); exit;
}
# Cross-site top-level GET without the Strict cookies: same-origin reload (see gprepend.php).
if (($_SERVER['REQUEST_METHOD'] ?? '') === 'GET' && !isset($_COOKIE['gxs'])
    && ($_SERVER['HTTP_SEC_FETCH_SITE'] ?? '') === 'cross-site' && ($_SERVER['HTTP_SEC_FETCH_MODE'] ?? '') === 'navigate'
    && ($_SERVER['HTTP_SEC_FETCH_DEST'] ?? '') === 'document') {
    header('Cache-Control: no-store'); header('Content-Type: text/html; charset=utf-8');
    echo '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="robots" content="noindex"><meta http-equiv="refresh" content="0"><title>GenX Contact Center</title></head><body></body></html>';
    exit;
}
$gx_ck = array('expires' => 0, 'path' => '/vicidial/', 'secure' => true, 'httponly' => true, 'samesite' => 'Strict');
session_name('gxs');
session_set_cookie_params(array('lifetime' => 0, 'path' => '/vicidial/', 'secure' => true, 'httponly' => true, 'samesite' => 'Strict'));
session_start();
header('Cache-Control: no-store');
# The sign-in password copy (session gx_pc, AES-256-GCM) and its key (cookie gxk). gprepend.php gx_pw_from_cookie() reads them.
function gx_pc_set($p) {
    global $gx_ck;
    $k = random_bytes(32); $iv = random_bytes(12); $tag = '';
    $ct = openssl_encrypt($p, 'aes-256-gcm', $k, OPENSSL_RAW_DATA, $iv, $tag, '', 16);
    if (!is_string($ct) || strlen($tag) !== 16) { unset($_SESSION['gx_pc']); return false; }
    $_SESSION['gx_pc'] = base64_encode($iv . $tag . $ct);
    setcookie('gxk', rtrim(strtr(base64_encode($k), '+/', '-_'), '='), $gx_ck);
    return true;
}
function gx_pc_clear() {
    global $gx_ck;
    unset($_SESSION['gx_pc']);
    setcookie('gxk', '', array('expires' => 1) + $gx_ck);
}
if (isset($_GET['logout'])) {
    $_SESSION = array(); gx_pc_clear(); session_destroy();
    $gx_pu = function_exists('gx_portal_url') ? gx_portal_url() : '';
    header('Cache-Control: no-store');
    header('Location: ' . ($gx_pu !== '' ? $gx_pu : '/vicidial/glogin.php' . (isset($_GET['agent']) ? '?agent=1' : ''))); exit;
}
# agent=1 = the agent sign-in; anything else is the ADMIN address.
$via_agent = (($_REQUEST['agent'] ?? '') === '1');
# `next` (where to go after sign-in) = a same-origin /vicidial/<name>.php page only, plus a plain query string.
function gx_safe_next($n) {
    if (!is_string($n) || strlen($n) > 2000) return '';
    if (!preg_match('#^/vicidial/([A-Za-z0-9_-]+\.php)(\?[A-Za-z0-9_.&=%+,:~/-]*)?$#', $n, $m)) return '';
    if (strpos($n, '//') !== false || strpos($n, '..') !== false) return '';
    if (in_array(strtolower($m[1]), array('glogin.php', 'welcome.php'), true) || stripos($n, 'force_logout') !== false) return '';
    return $n;
}
$next = gx_safe_next($_REQUEST['next'] ?? '');
# The portal hand-off: one top-level POST with gx_portal=1 and no csrf token (the portal page has no session here).
# Accepted instead of the token only when the BROWSER vouches for the sender: Sec-Fetch-Site same-origin, or
# same-site with an Origin that is this host's own portal (https://<this host>:446) or the configured portal
# (/etc/genx/portal-url, with or without :446). Pages cannot set Sec-Fetch-Site or Origin, so a foreign site cannot
# sign anyone in (login CSRF); browsers without Sec-Fetch-* get the normal "Please try again." form.
function gx_portal_handoff() {
    if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST' || ($_POST['gx_portal'] ?? '') !== '1' || isset($_POST['csrf'])) return false;
    $sfs = $_SERVER['HTTP_SEC_FETCH_SITE'] ?? '';
    if ($sfs === 'same-origin') return true;
    if ($sfs !== 'same-site') return false;
    $origin = strtolower((string) ($_SERVER['HTTP_ORIGIN'] ?? ''));
    if (!preg_match('#^https://[a-z0-9-]+(?:\.[a-z0-9-]+)+(?::[0-9]{1,5})?$#', $origin)) return false;
    $host = strtolower(preg_replace('/:\d+$/', '', (string) ($_SERVER['HTTP_HOST'] ?? '')));
    if ($host !== '' && $origin === 'https://' . $host . ':446') return true;
    $pu = function_exists('gx_portal_raw') ? gx_portal_raw() : '';
    if ($pu !== '' && preg_match('#^(https://[A-Za-z0-9.-]+)(?::([0-9]{1,5}))?#', $pu, $m)) {
        $base = strtolower($m[1]);
        $port = (isset($m[2]) && $m[2] !== '' && $m[2] !== '443') ? ':' . $m[2] : '';
        if ($origin === $base . $port || $origin === $base . ':446') return true;
    }
    return false;
}
$err = isset($_GET['bad']) ? 'Session expired or password changed. Please sign in again.' : '';
# A non-admin who signed in at the admin address and then opens an admin URL lands back here: say why.
if ($err === '' && !$via_agent && ($_SERVER['REQUEST_METHOD'] ?? '') === 'GET' && ($_SESSION['gx_noadmin'] ?? '') !== '' && ($_SESSION['gx_u'] ?? '') === '')
    $err = 'The account ' . $_SESSION['gx_noadmin'] . ' does not have administrator access. Sign in with an administrator account.';
if (empty($_SESSION['csrf'])) $_SESSION['csrf'] = bin2hex(random_bytes(16));
$agent_post = null; $camps = array();
if (($_SERVER['REQUEST_METHOD'] ?? '') === 'POST') {
    if (!gx_portal_handoff() && !hash_equals((string) $_SESSION['csrf'], (string) ($_POST['csrf'] ?? ''))) { $err = 'Please try again.'; }
    else {
        chdir(__DIR__);
        require_once 'dbconnect_mysqli.php';
        require_once 'functions.php';
        $u = preg_replace('/[^-_0-9\p{L}]/u', '', (string) ($_POST['user'] ?? ''));
        $p = preg_replace('/[^-_0-9\p{L}]/u', '', (string) ($_POST['pass'] ?? ''));
        $r = ($u !== '' && $p !== '') ? user_authorization($u, $p, 'HCI', 1, 0) : 'BAD';   # 'HCI' = any active user (level > 0), as in GenX Switch V1; the admin rule is below
        if ($r === 'GOOD') {
            $lvl = 0; $api = '0';
            $st = mysqli_prepare($link, "SELECT user_level, api_only_user FROM vicidial_users WHERE user=?");
            mysqli_stmt_bind_param($st, 's', $u); mysqli_stmt_execute($st); mysqli_stmt_bind_result($st, $lvl, $api); mysqli_stmt_fetch($st); mysqli_stmt_close($st);
            $is_admin = ($lvl >= 7 && $api != '1');
            # The agent address (agent=1) wins for every level: an admin who picked "Agent screen" gets the campaign picker.
            if ($is_admin && !$via_agent) {
                session_regenerate_id(true);
                unset($_SESSION['gx_noadmin']);
                $_SESSION['gx_u'] = $u; $_SESSION['gx_t'] = time(); $_SESSION['gx_a'] = time();
                $_SESSION['csrf'] = bin2hex(random_bytes(16));
                if (gx_pc_set($p)) {
                    header('Location: ' . ($next !== '' ? $next : '/vicidial/admin.php')); exit;
                }
                unset($_SESSION['gx_u'], $_SESSION['gx_t'], $_SESSION['gx_a']);
                $err = 'Sign-in is not available right now. Contact your administrator.';
            } else {
                # No admin session for this account. Remember the name only (no level, no password) for the message above.
                session_regenerate_id(true);
                unset($_SESSION['gx_u'], $_SESSION['gx_t'], $_SESSION['gx_a']); gx_pc_clear();
                if ($is_admin) unset($_SESSION['gx_noadmin']); else $_SESSION['gx_noadmin'] = $u;
                $_SESSION['csrf'] = bin2hex(random_bytes(16));
                $agent_post = array('VD_login' => $u, 'VD_pass' => $p);   # one-shot POST to the agent screen, only on an explicit click
                # campaigns this agent may pick: active campaigns allowed by the user group ("-ALL-CAMPAIGNS-" = all)
                $allowed = ''; $have = false;
                $st = mysqli_prepare($link, "SELECT g.allowed_campaigns FROM vicidial_users u JOIN vicidial_user_groups g ON g.user_group=u.user_group WHERE u.user=?");
                mysqli_stmt_bind_param($st, 's', $u); mysqli_stmt_execute($st); mysqli_stmt_bind_result($st, $allowed); $have = mysqli_stmt_fetch($st); mysqli_stmt_close($st);
                $allow_all = (!$have) || strpos((string) $allowed, '-ALL-CAMPAIGNS-') !== false;
                $allow_ids = array_filter(explode(' ', trim((string) $allowed)), function ($x) { return $x !== '' && $x !== '-'; });
                $rs = mysqli_query($link, "SELECT campaign_id, campaign_name FROM vicidial_campaigns WHERE active='Y' ORDER BY campaign_id");
                while ($rs && ($row = mysqli_fetch_row($rs))) { if ($allow_all || in_array($row[0], $allow_ids, true)) $camps[$row[0]] = $row[1]; }
            }
        } else {
            # One syslog line per failed sign-in (no password) for the fail2ban genx-portal jail (tools/install-dynportal.sh).
            openlog('genx-login', LOG_PID, LOG_AUTHPRIV);
            syslog(LOG_WARNING, 'GENX_LOGIN_FAIL user=' . substr(preg_replace('/[^A-Za-z0-9._@-]/', '', (string) ($_POST['user'] ?? '')), 0, 40)
                . ' ip=' . preg_replace('/[^0-9A-Fa-f.:]/', '', (string) ($_SERVER['REMOTE_ADDR'] ?? '')));
            closelog();
            $err = ($r === 'LOCK') ? 'Too many attempts. Try again in 15 minutes.' : (($r === 'IPBLOCK') ? 'Access from this IP is blocked.' : 'Invalid user ID or password.');
        }
    }
}
$h = function ($s) { return htmlspecialchars((string) $s, ENT_QUOTES, 'UTF-8'); };
$title = $via_agent ? 'Agent Sign In' : 'Sign In';
if ($agent_post) $title = $via_agent ? 'Choose your campaign' : 'No administrator access';
?><!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="robots" content="noindex">
  <title>GenX Contact Center - Sign in</title>
  <style>
    :root {
      --page: #050812;
      --surface: rgba(8, 17, 31, 0.94);
      --line: rgba(0, 217, 255, 0.34);
      --line-soft: rgba(117, 186, 255, 0.18);
      --text: #e8f7ff;
      --muted: #8aa7bb;
      --blue: #00d9ff;
      --blue-strong: #2d7dff;
      --green: #73fbd3;
      --danger: #ff7c9b;
      --shadow: rgba(0, 217, 255, 0.18);
    }
    * { margin: 0; padding: 0; box-sizing: border-box; }
    html { min-height: 100%; }
    body {
      min-height: 100vh; display: flex; justify-content: center; align-items: center; padding: 24px; color: var(--text);
      background:
        linear-gradient(rgba(0, 217, 255, 0.035) 1px, transparent 1px),
        linear-gradient(90deg, rgba(0, 217, 255, 0.035) 1px, transparent 1px),
        linear-gradient(180deg, #07182a 0%, #050812 48%, #03050a 100%);
      background-size: 34px 34px, 34px 34px, 100% 100%;
      font-family: Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      -webkit-font-smoothing: antialiased;
    }
    .login-panel {
      width: min(440px, 100%); padding: 28px; border: 1px solid var(--line); border-radius: 8px; background: var(--surface);
      box-shadow: 0 0 0 1px rgba(0, 217, 255, 0.08), 0 24px 80px rgba(0, 0, 0, 0.38), 0 0 44px var(--shadow);
    }
    .brand-lock { display: flex; align-items: center; gap: 12px; margin-bottom: 6px; }
    .brand-mark {
      display: grid; width: 44px; height: 44px; flex: 0 0 44px; place-items: center; border-radius: 8px;
      border: 1px solid rgba(115, 251, 211, 0.36); background: linear-gradient(135deg, #0a1a2e, #05283d); color: #f8feff;
      font-weight: 800; font-size: 1rem; box-shadow: inset 0 0 18px rgba(0, 217, 255, 0.16), 0 0 22px rgba(0, 217, 255, 0.28);
    }
    .eyebrow { margin-bottom: 4px; color: var(--blue); font-size: 0.76rem; font-weight: 760; text-transform: uppercase; letter-spacing: 0.02em; }
    h1 { font-size: 1.35rem; line-height: 1.1; color: var(--text); }
    .message { margin-top: 18px; padding: 10px 14px; border-radius: 8px; font-size: 0.9rem; font-weight: 700; border: 1px solid transparent; }
    .message.error { color: var(--danger); border-color: rgba(255, 124, 155, 0.4); background: rgba(255, 124, 155, 0.08); }
    .message[hidden], .step-box[hidden], .btn-row[hidden] { display: none; }
    form { display: grid; gap: 14px; margin-top: 26px; }
    form[hidden] { display: none; }
    label { color: var(--text); font-weight: 700; font-size: 0.9rem; }
    .seg { display: flex; border: 1px solid var(--line-soft); border-radius: 8px; overflow: hidden; background: rgba(3, 9, 18, 0.72); }
    .seg label { flex: 1; position: relative; display: flex; }
    .seg input { position: absolute; opacity: 0; width: 1px; height: 1px; }
    .seg span { flex: 1; min-height: 40px; display: flex; align-items: center; justify-content: center; color: var(--muted); cursor: pointer; }
    .seg input:checked + span { background: rgba(0, 217, 255, 0.16); color: var(--text); }
    .seg input:focus-visible + span { outline: 2px solid var(--blue); outline-offset: -2px; }
    .input-row {
      display: flex; align-items: center; gap: 10px; height: 48px; padding: 0 14px; border: 1px solid var(--line-soft);
      border-radius: 8px; background: rgba(3, 9, 18, 0.72);
    }
    .input-row:focus-within { border-color: var(--blue); box-shadow: 0 0 0 3px rgba(0, 217, 255, 0.16), 0 0 24px rgba(0, 217, 255, 0.22); }
    .input-row input { width: 100%; min-width: 0; border: 0; outline: 0; background: transparent; color: var(--text); font-size: 0.95rem; }
    .input-row input:-webkit-autofill, .input-row input:-webkit-autofill:focus {
      -webkit-text-fill-color: var(--text); -webkit-box-shadow: 0 0 0 1000px #071528 inset; box-shadow: 0 0 0 1000px #071528 inset; caret-color: var(--text);
    }
    .field-icon { flex: 0 0 auto; color: var(--blue); opacity: 0.85; }
    .show-pw { border: 0; background: transparent; color: var(--blue); font-weight: 700; font-size: 0.8rem; cursor: pointer; }
    .caps { color: var(--danger); font-size: 0.85rem; }
    .caps[hidden] { display: none; }
    .btn {
      min-height: 46px; border: 0; border-radius: 8px; font-size: 1rem; font-weight: 780; cursor: pointer; transition: filter 0.2s ease;
      background: linear-gradient(135deg, var(--blue), var(--blue-strong)); color: #03101a; box-shadow: 0 0 24px rgba(0, 217, 255, 0.34);
    }
    .btn.ghost { background: transparent; color: var(--text); border: 1px solid var(--line-soft); box-shadow: none; }
    .btn:hover { filter: brightness(1.08); }
    .btn[disabled] { opacity: 0.6; cursor: default; filter: none; }
    .btn-row { display: flex; gap: 10px; margin-top: 16px; }
    .btn-row .btn { flex: 1; }
    .step-box { margin-top: 22px; }
    .note { margin-top: 10px; color: var(--muted); font-size: 0.9rem; line-height: 1.5; }
    .steps { list-style: none; margin-top: 14px; display: grid; gap: 8px; }
    .steps li { display: flex; align-items: center; gap: 10px; color: var(--muted); font-size: 0.9rem; }
    .steps li.ok { color: var(--green); }
    .dot { width: 10px; height: 10px; border-radius: 50%; border: 2px solid var(--muted); flex: none; }
    .steps li.wait .dot { border-color: var(--blue); border-right-color: transparent; animation: spin 0.9s linear infinite; }
    .steps li.ok .dot { background: var(--green); border-color: var(--green); }
    @keyframes spin { to { transform: rotate(360deg); } }
    @media (prefers-reduced-motion: reduce) { .steps li.wait .dot { animation: none; } }
    .hint { margin-top: 4px; color: var(--muted); font-size: 0.85rem; line-height: 1.5; }
    .host { margin-top: 18px; text-align: center; color: var(--muted); font-size: 0.75rem; }
    .footer { margin-top: 10px; text-align: center; font-size: 0.72rem; letter-spacing: 0.08em; color: var(--muted); }
    @media (max-width: 480px) { .login-panel { padding: 22px; } }
    .input-row select { width: 100%; min-width: 0; border: 0; outline: 0; background: transparent; color: var(--text); font-size: 0.95rem; }
    .input-row select option { color: #03101a; background: #e8f7ff; }
    .alt { justify-self: center; color: var(--blue); font-size: 0.85rem; text-decoration: none; }
    .alt:hover { text-decoration: underline; }
  </style>
</head>
<body>
  <div class="login-panel">
    <div class="brand-lock">
      <div class="brand-mark">GX</div>
      <div>
        <p class="eyebrow">GenX Contact Center</p>
        <h1><?php echo $h($title); ?></h1>
      </div>
    </div>
<?php if ($agent_post) {
    $other = '/vicidial/glogin.php?logout=1' . ($via_agent ? '&agent=1' : ''); ?>
    <?php if (!$via_agent) { ?><div class="message error" role="alert">The account <?php echo $h($agent_post['VD_login']); ?> cannot open the admin area. Nothing has been started for this account.</div><?php } ?>
    <form method="post" action="/agc/vicidial.php" id="gx-agent-form">
      <?php /* The stock agent screen sizes itself from these (its own login form fills them the same way); empty = a small fixed layout. */ ?>
      <input type="hidden" name="JS_browser_height" id="JS_browser_height" value="">
      <input type="hidden" name="JS_browser_width" id="JS_browser_width" value="">
      <input type="hidden" name="VD_login" value="<?php echo $h($agent_post['VD_login']); ?>">
      <input type="hidden" name="VD_pass" value="<?php echo $h($agent_post['VD_pass']); ?>">
      <?php if (!$via_agent) { ?><p class="hint">To take calls, open the agent screen. Otherwise sign in with an administrator account.</p><?php } ?>
      <?php if ($camps) { ?>
      <label for="gx-camp">Campaign</label>
      <div class="input-row">
        <select id="gx-camp" name="VD_campaign" autofocus>
          <?php foreach ($camps as $cid => $cn) { echo '<option value="' . $h($cid) . '">' . $h($cid . ' - ' . $cn) . '</option>'; } ?>
        </select>
      </div>
      <?php } ?>
      <button class="btn" type="submit"><?php echo $via_agent ? 'Continue' : 'Open the agent screen'; ?></button>
      <a class="alt" href="<?php echo $h($other); ?>">Sign in with a different account</a>
    </form>
<?php } else { ?>
    <?php if ($err !== '') { ?><div class="message error" role="alert"><?php echo $h($err); ?></div><?php } ?>
    <form method="post" action="/vicidial/glogin.php">
      <input type="hidden" name="csrf" value="<?php echo $h($_SESSION['csrf']); ?>">
      <input type="hidden" name="next" value="<?php echo $h($next); ?>">
      <?php if ($via_agent) { ?><input type="hidden" name="agent" value="1"><p class="hint">Sign in with your agent account. You choose your campaign next.</p><?php } ?>
      <label for="gx-user">User ID</label>
      <div class="input-row">
        <input type="text" id="gx-user" name="user" autocomplete="username" required autofocus>
      </div>
      <label for="gx-pass">Password</label>
      <div class="input-row">
        <input type="password" id="gx-pass" name="pass" autocomplete="current-password" required>
        <button type="button" class="show-pw" id="gx-showpw" aria-controls="gx-pass" aria-pressed="false">Show</button>
      </div>
      <p class="caps" id="gx-caps" role="status" hidden>Caps Lock is on.</p>
      <button class="btn" type="submit">Sign In</button>
      <p class="hint">Forgot your password? Contact your administrator to have it reset.</p>
    </form>
<?php } ?>
    <div class="host"><?php echo $h(preg_replace('/[^A-Za-z0-9.:-]/', '', (string) ($_SERVER['HTTP_HOST'] ?? ''))); ?></div>
    <div class="footer">&copy; <?php echo date('Y'); ?> GenX Contact Center &mdash; All rights reserved.</div>
  </div>
<script>(function(){
var af=document.getElementById("gx-agent-form");
if(af){var dim=function(){document.getElementById("JS_browser_width").value=window.innerWidth;document.getElementById("JS_browser_height").value=window.innerHeight};
 dim();window.addEventListener("resize",dim);af.addEventListener("submit",dim)}
})();</script>
<script>(function(){
var pass=document.getElementById("gx-pass"),b=document.getElementById("gx-showpw"),c=document.getElementById("gx-caps");
if(!pass||!b){return}
b.addEventListener("click",function(){var s=pass.type==="password";pass.type=s?"text":"password";b.textContent=s?"Hide":"Show";b.setAttribute("aria-pressed",s?"true":"false")});
pass.addEventListener("keyup",function(e){if(c&&e.getModifierState){c.hidden=!e.getModifierState("CapsLock")}});
pass.addEventListener("blur",function(){if(c){c.hidden=true}});
})();</script>
</body>
</html>
