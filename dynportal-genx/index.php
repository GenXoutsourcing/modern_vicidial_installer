<?php
# index.php - GenX Contact Center one-link sign-in (DynPortal vhost :446 DirectoryIndex; on an agent LB also 443 for
# IPs that are not allowed yet). Ported from GenX Switch V1 W53 L-GLOGIN, with this repo's GenX Contact Center look.
# The user signs in once here: signin.php checks the account exactly like valid8.php and allows this network (the
# VICIBOX row), then this page waits (polls) until the sign-in host (443) and, for agents, the webphone host (8089)
# answer. With the single sign-on installed on the target (tools/install-genx-sso.sh: /vicidial/glogin.php) it then
# hands the same credentials to glogin.php in one top-level POST, so nobody types them twice; the password lives only
# in this page's JS memory until then: never in a URL, cookie or storage. Any other target is opened with a plain
# navigation and asks for the password again (see README "One-link sign-in").
# Referrer-Policy strict-origin-when-cross-origin, not no-referrer/same-origin: the hand-off POST must carry a real
# Origin (glogin.php checks it); cross-origin requests get the origin only, never the path.
header('Cache-Control: no-store');
header('X-Frame-Options: DENY');
header('Referrer-Policy: strict-origin-when-cross-origin');
$h = function ($s) { return htmlspecialchars((string) $s, ENT_QUOTES, 'UTF-8'); };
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
  </style>
</head>
<body>
  <div class="login-panel">
    <div class="brand-lock">
      <div class="brand-mark">GX</div>
      <div>
        <p class="eyebrow">GenX Contact Center</p>
        <h1 id="gx-title">Sign In</h1>
      </div>
    </div>

    <div class="message error" id="gx-err" role="alert" hidden></div>

    <form id="gx-form" method="post" action="#" novalidate>
      <div class="seg" role="radiogroup" aria-label="Open">
        <label><input type="radio" name="mode" value="agent" checked><span>Agent screen</span></label>
        <label><input type="radio" name="mode" value="admin"><span>Admin</span></label>
      </div>

      <label for="gx-user">User ID</label>
      <div class="input-row">
        <svg class="field-icon" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2"/><circle cx="12" cy="7" r="4"/></svg>
        <input type="text" id="gx-user" name="user" autocomplete="username" required autofocus>
      </div>

      <label for="gx-pass">Password</label>
      <div class="input-row">
        <svg class="field-icon" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="11" width="18" height="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/></svg>
        <input type="password" id="gx-pass" name="pass" autocomplete="current-password" required>
        <button type="button" class="show-pw" id="gx-showpw" aria-controls="gx-pass" aria-pressed="false">Show</button>
      </div>
      <p class="caps" id="gx-caps" role="status" hidden>Caps Lock is on.</p>

      <button class="btn" id="gx-go" type="submit">Sign In</button>
      <p class="hint">Forgot your password? Contact your administrator to have it reset.</p>
    </form>

    <div class="step-box" id="gx-wait" hidden aria-live="polite">
      <div class="note" id="gx-wait-note"></div>
      <ul class="steps" id="gx-steps"></ul>
      <div class="message error" id="gx-wait-err" role="alert" hidden></div>
      <div class="btn-row" id="gx-wait-btns" hidden>
        <button type="button" class="btn ghost" id="gx-retry">Check again</button>
        <button type="button" class="btn" id="gx-cont">Continue</button>
      </div>
    </div>

    <div class="host"><?php echo $h(preg_replace('/[^A-Za-z0-9.:-]/', '', (string) ($_SERVER['HTTP_HOST'] ?? ''))); ?></div>
    <div class="footer">&copy; <?php echo date('Y'); ?> GenX Contact Center &mdash; All rights reserved.</div>
  </div>
  <noscript><style>#gx-form{display:none}</style><p style="position:fixed;top:12px;left:0;right:0;text-align:center">JavaScript is required here. Use <a href="valid8.php" style="color:#00d9ff">the classic access page</a> instead.</p></noscript>
<script>(function(){
var $=function(i){return document.getElementById(i)};
var form=$("gx-form"),user=$("gx-user"),pass=$("gx-pass"),go=$("gx-go"),err=$("gx-err");
var wait=$("gx-wait"),steps=$("gx-steps"),werr=$("gx-wait-err"),wbtns=$("gx-wait-btns"),wnote=$("gx-wait-note");
var CAP=30000,TICK=1000,TIMEOUT=1500,cred=null,res=null,timer=null,started=0,busy=false;
try{if(localStorage.getItem("genx-portal-mode")==="admin"){form.querySelector("input[value=admin]").checked=true}}catch(e){}
function mode(){var r=form.querySelector("input[name=mode]:checked");return r?r.value:"agent"}
function showErr(m){err.textContent=m;err.hidden=!m}
function bust(u){return u+(u.indexOf("?")<0?"?":"&")+"gxp="+Date.now()}
/* One probe. kind "img": ready only when a real image loads (on an agent LB the portal answers 404 for the probe path
   until this IP is allowed). Otherwise: any answer (opaque no-cors) = the port is reachable; drop/reset/timeout = not yet. */
function probe(p){
 if(p.kind==="img"){return new Promise(function(ok){var im=new Image(),done=false,t=setTimeout(function(){fin(false)},TIMEOUT);
  function fin(v){if(done)return;done=true;clearTimeout(t);im.onload=im.onerror=null;if(!v){im.src=""}ok(v)}
  im.onload=function(){fin(im.naturalWidth>0)};im.onerror=function(){fin(false)};im.referrerPolicy="no-referrer";im.src=bust(p.url)})}
 var c=new AbortController(),t=setTimeout(function(){c.abort()},TIMEOUT);
 return fetch(bust(p.url),{mode:"no-cors",cache:"no-store",credentials:"omit",signal:c.signal,referrerPolicy:"no-referrer"})
  .then(function(){clearTimeout(t);return true},function(){clearTimeout(t);return false})}
function paint(){steps.innerHTML="";res.probes.forEach(function(p){var li=document.createElement("li");li.className=p.ok?"ok":"wait";
 var d=document.createElement("span");d.className="dot";li.appendChild(d);
 li.appendChild(document.createTextNode((p.name==="Phone"?"Phone connection":"Sign-in page")+(p.ok?": ready":": waiting")));steps.appendChild(li)})}
/* Hand the credentials to glogin.php (single sign-on): one top-level POST, then forget them. Any other target: plain navigation. */
function handoff(){if(timer){clearTimeout(timer);timer=null}
 if(!res||!res.target){return}
 if(res.handoff!=="post"||!cred){cred=null;window.location.assign(res.target);return}
 var f=document.createElement("form");f.method="post";f.action=res.target;f.style.display="none";
 var add=function(n,v){var i=document.createElement("input");i.type="hidden";i.name=n;i.value=v;f.appendChild(i)};
 add("user",cred.u);add("pass",cred.p);add("gx_portal","1");if(res.role==="agent"){add("agent","1")}
 document.body.appendChild(f);cred=null;f.submit()}
function done(){$("gx-title").textContent="Access is open";wbtns.hidden=true;handoff()}
function tick(){
 if(res.probes.every(function(p){return p.ok})){done();return}
 Promise.all(res.probes.filter(function(p){return !p.ok}).map(function(p){return probe(p).then(function(v){if(v){p.ok=true}})})).then(function(){paint();
  if(res.probes.every(function(p){return p.ok})){done();return}
  if(Date.now()-started>=CAP){werr.textContent="Your access is taking longer than usual. Check again, or Continue to try the sign-in page now.";werr.hidden=false;wbtns.hidden=false;return}
  timer=setTimeout(tick,TICK)})}
function startPoll(){werr.hidden=true;wbtns.hidden=true;started=Date.now();res.probes.forEach(function(p){p.ok=false});paint();tick()}
$("gx-retry").addEventListener("click",startPoll);
$("gx-cont").addEventListener("click",handoff);
form.addEventListener("submit",function(e){e.preventDefault();if(busy)return;
 var u=user.value.trim(),p=pass.value,m=mode();if(!u||!p){showErr("Enter your user ID and password.");return}
 busy=true;go.disabled=true;showErr("");
 try{localStorage.setItem("genx-portal-mode",m)}catch(e){}
 var body=new URLSearchParams();body.set("user",u);body.set("pass",p);body.set("mode",m);
 fetch("signin.php",{method:"POST",headers:{"X-GenX-Portal":"1"},body:body,credentials:"same-origin",cache:"no-store"})
 .then(function(r){return r.json()}).then(function(j){busy=false;go.disabled=false;pass.value="";
  if(!j||!j.ok){p=null;showErr((j&&j.msg)||"Sign-in failed. Try again.");pass.focus();return}
  if(j.handoff==="post"&&j.role!=="none"){cred={u:u,p:p}}p=null;res=j;form.hidden=true;wait.hidden=false;
  var n=[];if(j.note){n.push(j.note)}
  if(j.allowed==="unknown-ip"){n.push("Your network address could not be confirmed, so it was not allowed automatically. Ask your administrator to allow it.")}
  if(j.role==="none"){$("gx-title").textContent="This network is allowed";n.push("Access starts within a minute. Open your agent or admin link to sign in.");wnote.textContent=n.join(" ");return}
  $("gx-title").textContent="Opening your access";
  n.push("Allowing this network. This usually takes a few seconds."+(j.handoff==="post"?"":" The "+(j.role==="admin"?"admin":"agent")+" sign-in page opens next; sign in there with the same user ID and password."));
  wnote.textContent=n.join(" ");
  startPoll()})
 .catch(function(){busy=false;go.disabled=false;pass.value="";p=null;cred=null;showErr("Sign-in is not reachable right now. Try again in a minute.")})});
var b=$("gx-showpw"),c=$("gx-caps");
b.addEventListener("click",function(){var s=pass.type==="password";pass.type=s?"text":"password";b.textContent=s?"Hide":"Show";b.setAttribute("aria-pressed",s?"true":"false")});
pass.addEventListener("keyup",function(e){if(e.getModifierState)c.hidden=!e.getModifierState("CapsLock")});
pass.addEventListener("blur",function(){c.hidden=true});
})();</script>
</body>
</html>
