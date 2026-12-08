#!/usr/bin/python3 -I
"""WordPress checks of the upgrade test (decision 0090), run inside the node.

The site, a Coraza probe, the login of admin (the app secret, read from
/etc/keel/secrets/app_password and never printed), a post (write) and its
read back, a media upload and the file served with the same bytes.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from webcheck import Client, multipart, result, stamp  # noqa: E402

home = subprocess.run(["wp", "--allow-root", "--path=/var/www/wordpress", "option", "get", "home"],
                      capture_output=True, text=True).stdout.strip()
c = Client(urllib.parse.urlparse(home).hostname or "localhost")
s, h, d = c.req("GET", "/wp-login.php")
result(s == 200 and b'id="loginform"' in d, "login-page", s)
s, h, d = c.req("GET", "/?q=" + urllib.parse.quote("<script>alert(1)</script>"))
result(s == 403, "coraza-probe", s)
c.cookies["wordpress_test_cookie"] = "WP%20Cookie%20check"
pw = open("/etc/keel/secrets/app_password").read().strip()
form = urllib.parse.urlencode({"log": "admin", "pwd": pw, "wp-submit": "Log In",
                               "redirect_to": "/wp-admin/", "testcookie": "1"}).encode()
del pw
s, h, d = c.req("POST", "/wp-login.php", form, {"Content-Type": "application/x-www-form-urlencoded"})
result(s == 302 and "wp-admin" in h.get("location", ""), "login", s)
s, h, d = c.req("GET", "/wp-admin/post-new.php")
rest = re.search(rb'wpApiSettings\s*=\s*\{[^;]*?"nonce":"([0-9a-f]+)"', d)
rest = rest.group(1).decode() if rest else ""
s, h, d = c.req("GET", "/wp-admin/media-new.php")
up = re.search(rb'"_wpnonce":"([0-9a-f]+)"', d)
up = up.group(1).decode() if up else ""
text = f"Keel upgrade test {stamp()}."
body = json.dumps({"title": "Upgrade test", "content": f"<p>{text}</p>", "status": "publish"}).encode()
s, h, d = c.req("POST", "/wp-json/wp/v2/posts", body, {"Content-Type": "application/json", "X-WP-Nonce": rest})
post = json.loads(d) if s in (200, 201) else {}
result(bool(post.get("id")), "post-create", s)
if post.get("link"):
    p = urllib.parse.urlparse(post["link"])
    s, h, d = c.req("GET", p.path + ("?" + p.query if p.query else ""))
    result(s == 200 and text.encode() in d, "post-read-back", s)
if post.get("id"):
    # the block editor saves an existing post as core-data does: PUT through
    # wp.apiFetch, which sends it as a POST with X-HTTP-Method-Override
    body = json.dumps({"title": "Upgrade test, updated"}).encode()
    s, h, d = c.req("POST", f"/wp-json/wp/v2/posts/{post['id']}", body,
                    {"Content-Type": "application/json", "X-WP-Nonce": rest,
                     "X-HTTP-Method-Override": "PUT"})
    result(s == 200 and b"Upgrade test, updated" in d, "post-update", s)
blob = os.urandom(1024 * 1024)
body, ct = multipart([("name", b"ut.bin"), ("action", b"upload-attachment"), ("_wpnonce", up.encode())],
                     [("async-upload", "ut.txt", "text/plain", blob.hex().encode())])
s, h, d = c.req("POST", "/wp-admin/async-upload.php", body, {"Content-Type": ct}, timeout=300)
try:
    data = json.loads(d).get("data") or {}
except ValueError:
    data = {}
result(s == 200 and data.get("id"), "media-upload", s)
if data.get("url"):
    s, h, got = c.req("GET", urllib.parse.urlparse(data["url"]).path)
    result(s == 200 and hashlib.sha256(got).digest() == hashlib.sha256(blob.hex().encode()).digest(),
           "media-served", s)
for kind, item in (("posts", post.get("id")), ("media", data.get("id"))):
    if item:
        # a POST with X-HTTP-Method-Override, as the block editor sends it
        # (wp.apiFetch): Coraza refuses the method DELETE by policy (rule
        # 911100), and rule 10105 lets the override header through
        s, h, d = c.req("POST", f"/wp-json/wp/v2/{kind}/{item}?force=true", b"",
                        {"X-WP-Nonce": rest, "X-HTTP-Method-Override": "DELETE"})
        result(s == 200, f"{kind}-delete", s)
