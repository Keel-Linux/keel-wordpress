#!/usr/bin/python3 -I
"""The WordPress checks of the operator journey (handbook decision 0109).

keel-commission --journey of Keel-Linux/.github runs them inside the node,
as root, from a copy of tests/. Each prints "pass|fail<TAB>PART<TAB>DETAIL"
lines (output lines of tests/journey.yaml) and never a secret.

    reset     a new user with the address JOURNEY_MAIL_TO asks for a new
              password on /wp-login.php?action=lostpassword, through the
              front (nginx, Coraza, Anubis); prints "recipient<TAB>ADDRESS",
              the address WordPress has for that user
    editor    with the WAF in front, the block editor creates, saves (PUT)
              and deletes (DELETE) a post as wp.apiFetch sends them: a POST
              with X-HTTP-Method-Override
    plugins   wp-admin installs a plugin (REST), updates an older version
              of a plugin (admin-ajax update-plugin), and turns on the
              auto-update of a plugin (admin-ajax toggle-auto-updates),
              which must take effect
    core      the core Update button of wp-admin (keel-core-update.php,
              decision 0107) updates the core through the root service
    cli       keel-wp with no arguments prints the help of wp-cli

The password of admin is /etc/keel/secrets/app_password when the file is
there, else JOURNEY_SECRET.
"""
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "upgrade-checks.d"))
from webcheck import Client, result, stamp  # noqa: E402

WPROOT = "/var/www/wordpress"
SECRET_FILE = "/etc/keel/secrets/app_password"
WAF_PROBE = "/?q=" + urllib.parse.quote("<script>alert(1)</script>")
STATUS = "/var/lib/keel-wordpress/status.json"
MU_PLUGIN = WPROOT + "/wp-content/mu-plugins/keel-core-update.php"
# an old release of a small plugin of wordpress.org, for the update
OLD_PLUGIN = ("classic-editor", "1.6.3")
NEW_PLUGIN = "hello-dolly"
CORE_WAIT = 1200


def wp(*args, user=None):
    """wp-cli as root (--allow-root), or as USER; the output, stripped"""
    cmd = ["wp", f"--path={WPROOT}"] + list(args)
    if user:
        cmd = ["runuser", "-u", user, "--"] + cmd
    else:
        cmd.insert(1, "--allow-root")
    return subprocess.run(cmd, capture_output=True, text=True).stdout.strip()


def password():
    try:
        with open(SECRET_FILE, encoding="utf-8") as handle:
            return handle.read().strip()
    except OSError:
        return os.environ.get("JOURNEY_SECRET", "")


def client():
    home = wp("option", "get", "home")
    return Client(urllib.parse.urlparse(home).hostname or "localhost")


def login(c):
    c.cookies["wordpress_test_cookie"] = "WP%20Cookie%20check"
    form = urllib.parse.urlencode({"log": "admin", "pwd": password(), "wp-submit": "Log In",
                                   "redirect_to": "/wp-admin/", "testcookie": "1"}).encode()
    s, h, _ = c.req("POST", "/wp-login.php", form, {"Content-Type": "application/x-www-form-urlencoded"})
    ok = s == 302 and "wp-admin" in h.get("location", "")
    result(ok, "login", s)
    return ok


def find(pattern, data):
    """The first group of PATTERN in the bytes DATA, as text, or ''"""
    match = re.search(pattern, data)
    return match.group(1).decode() if match else ""


def error_text(data):
    """The words of the login_error box of wp-login.php, with no markup"""
    box = re.search(rb'id="login_error"[^>]*>(.*?)</div>', data, re.S)
    if not box:
        return ""
    text = re.sub(rb"<[^>]+>", b" ", box.group(1)).decode(errors="replace")
    return " ".join(text.split())[:120]


def form(c, path, fields):
    return c.req("POST", path, urllib.parse.urlencode(fields).encode(),
                 {"Content-Type": "application/x-www-form-urlencoded"})


def reset():
    to = os.environ.get("JOURNEY_MAIL_TO", "")
    if not re.match(r"^[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+$", to):
        result(False, "address", "JOURNEY_MAIL_TO is not an address")
        return
    name = "journey" + re.sub(r"[^a-z0-9]", "", to.split("@")[0].lower())[-40:]
    wp("user", "create", name, to, "--role=subscriber", "--porcelain")
    used = wp("user", "get", name, "--field=user_email")
    print(f"recipient\t{used}", flush=True)
    c = client()
    s, _, d = c.req("GET", "/wp-login.php?action=lostpassword")
    result(s == 200 and b'id="lostpasswordform"' in d, "form", s)
    s, h, d = form(c, "/wp-login.php?action=lostpassword",
                   {"user_login": name, "redirect_to": "", "wp-submit": "Get New Password"})
    sent = s == 302 and "checkemail=confirm" in h.get("location", "")
    detail = s if sent else f"{s}: {error_text(d) or 'no confirmation'}"
    result(sent, "sent", detail)


def editor():
    c = client()
    s, _, _ = c.req("GET", WAF_PROBE)
    # with no WAF in front a delete passes for the wrong reason (rule 10105)
    if not result_and(s == 403, "waf", f"the WAF probe answers {s}, wants 403"):
        return
    if not login(c):
        return
    _, _, d = c.req("GET", "/wp-admin/post-new.php")
    nonce = find(rb'wpApiSettings\s*=\s*\{[^;]*?"nonce":"([0-9a-f]+)"', d)
    head = {"Content-Type": "application/json", "X-WP-Nonce": nonce}
    body = json.dumps({"title": "Journey", "content": f"<p>Journey {stamp()}</p>", "status": "draft"}).encode()
    s, _, d = c.req("POST", "/wp-json/wp/v2/posts", body, head)
    post = json.loads(d).get("id") if s == 201 else None
    result(bool(post), "create", s)
    if not post:
        return
    body = json.dumps({"title": "Journey, saved"}).encode()
    s, _, d = c.req("POST", f"/wp-json/wp/v2/posts/{post}", body, dict(head, **{"X-HTTP-Method-Override": "PUT"}))
    result(s == 200 and b"Journey, saved" in d, "save", s)
    s, _, _ = c.req("POST", f"/wp-json/wp/v2/posts/{post}?force=true", b"",
                    {"X-WP-Nonce": nonce, "X-HTTP-Method-Override": "DELETE"})
    result(s == 200, "delete", s)


def result_and(ok, part, detail):
    result(ok, part, detail)
    return ok


def json_list(text):
    """The list TEXT holds as JSON (PHP writes a / as \\/), or []"""
    try:
        value = json.loads(text)
    except ValueError:
        return []
    return list(value.values()) if isinstance(value, dict) else value if isinstance(value, list) else []


def ajax(c, fields):
    s, _, d = form(c, "/wp-admin/admin-ajax.php", fields)
    try:
        answer = json.loads(d)
    except ValueError:
        answer = {}
    return s, answer if isinstance(answer, dict) else {}


def plugins():
    name, old = OLD_PLUGIN
    wp("plugin", "delete", NEW_PLUGIN)
    installed = wp("plugin", "install", name, f"--version={old}", "--force", user="www-data")
    if not result_and(wp("plugin", "get", name, "--field=version") == old, "old-version",
                      f"{name} {old} installed by wp-cli: {installed[-80:]}"):
        return
    c = client()
    if not login(c):
        return
    # the REST nonce of wp-admin, as the editor page gives it
    _, _, d = c.req("GET", "/wp-admin/post-new.php")
    rest = find(rb'wpApiSettings\s*=\s*\{[^;]*?"nonce":"([0-9a-f]+)"', d)
    body = json.dumps({"slug": NEW_PLUGIN, "status": "inactive"}).encode()
    s, _, d = c.req("POST", "/wp-json/wp/v2/plugins", body, {"Content-Type": "application/json", "X-WP-Nonce": rest})
    result(s == 201, "install", f"{NEW_PLUGIN}: {s}")
    _, _, d = c.req("GET", "/wp-admin/plugins.php")
    updates = find(rb'"ajax_nonce":"([0-9a-f]+)"', d)
    plugin = f"{name}/{name}.php"
    s, answer = ajax(c, {"action": "update-plugin", "plugin": plugin, "slug": name, "_ajax_nonce": updates})
    now = wp("plugin", "get", name, "--field=version")
    message = (answer.get("data") or {}).get("errorMessage", "") if isinstance(answer.get("data"), dict) else ""
    result(answer.get("success") is True and now != old, "update", f"{name} {old} to {now}: {s} {message}")
    s, answer = ajax(c, {"action": "toggle-auto-updates", "state": "enable", "type": "plugin",
                         "asset": plugin, "_ajax_nonce": updates})
    listed = plugin in json_list(wp("option", "get", "auto_update_plugins", "--format=json"))
    allowed = wp("eval", 'echo (int) wp_is_auto_update_enabled_for_type("plugin");') == "1"
    detail = f"ajax {s} {answer.get('success')}, in auto_update_plugins: {listed}, auto-updates enabled: {allowed}"
    result(answer.get("success") is True and listed and allowed, "auto-update", detail)


def core():
    if not os.path.exists(MU_PLUGIN):
        result(False, "path", "no core update path: wp-content/mu-plugins/keel-core-update.php is not there (decision 0107)")
        return
    before = wp("core", "version")
    c = client()
    if not login(c):
        return
    _, _, d = c.req("GET", "/wp-admin/update-core.php")
    fields = re.findall(rb'<form method="post" action="update-core\.php\?action=(do-core-(?:upgrade|reinstall))"'
                        rb'.*?name="version" value="([0-9.]+)".*?</form>', d, re.S)
    nonce = find(rb'name="_wpnonce" value="([0-9a-f]+)"', d)
    if not result_and(bool(fields) and bool(nonce), "button", f"WordPress {before}: {len(fields)} update forms"):
        return
    action, version = fields[0][0].decode(), fields[0][1].decode()
    started = time.time()
    s, h, _ = form(c, f"/wp-admin/update-core.php?action={action}",
                   {"_wpnonce": nonce, "_wp_http_referer": "/wp-admin/update-core.php",
                    "version": version, "locale": "en_US", "upgrade": "Update"})
    queued = "keel-update=queued" in h.get("location", "")
    if not result_and(queued, "request", f"{action} {version}: {s} {h.get('location', '')[-60:]}"):
        return
    state = {}
    while time.time() - started < CORE_WAIT:
        try:
            with open(STATUS, encoding="utf-8") as handle:
                state = json.load(handle)
        except (OSError, ValueError):
            state = {}
        if os.path.getmtime(STATUS) >= started if os.path.exists(STATUS) else False:
            if state.get("state") not in (None, "running"):
                break
        time.sleep(10)
    after = wp("core", "version")
    result(state.get("state") == "done" and after == version, "update",
           f"{before} to {after}: {state.get('state', 'no status')} {str(state.get('message', ''))[:60]}")


def cli():
    run = subprocess.run(["keel-wp"], capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
    text = run.stdout + run.stderr
    result(run.returncode == 0 and "wp <command>" in text, "no-arguments",
           f"exit {run.returncode}: {text.strip().splitlines()[0][:80] if text.strip() else 'no output'}")


CHECKS = {"reset": reset, "editor": editor, "plugins": plugins, "core": core, "cli": cli}

if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] not in CHECKS:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    CHECKS[sys.argv[1]]()
