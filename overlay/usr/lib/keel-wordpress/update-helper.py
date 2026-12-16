#!/usr/bin/python3 -I
"""The parts of keel-wordpress-update that read JSON (decision 0107).

    update-helper.py targets INSTALLED     < releases JSON
        two lines: the latest release, and the latest release of the branch
        of INSTALLED (INSTALLED itself when the branch has no newer one)
    update-helper.py newer A B             exit 0 when version A > version B
    update-helper.py is-release VERSION    < releases JSON
        exit 0 when VERSION is a release api.wordpress.org knows
    update-helper.py read-request PATH
        the version and the user of the request of wp-admin, two lines; the
        file is removed. The web user wrote it: no link is followed, it must
        be a small regular file with exactly the four fields of
        keel-core-update.php. Its content is never printed.
    update-helper.py status STATE FROM TO SOURCE MESSAGE LOG PATH
        the status wp-admin shows, with the last 30 lines of LOG, written
        whole and then moved into place

The releases JSON is what https://api.wordpress.org/core/stable-check/1.0/
answers: {"VERSION": "latest" | "outdated" | "insecure", ...}.
An error exits 1 with the reason on stderr.
"""
import json
import os
import re
import stat
import sys
import time

VERSION = re.compile(r"[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?")
REQUEST_FIELDS = {"action", "version", "user", "time"}
REQUEST_MAX = 1024
LOG_LINES = 30


class Refused(Exception):
    """A value that is not accepted; the message says why."""


def key(version: str) -> tuple:
    return tuple(int(part) for part in version.split("."))


def releases(text: str) -> dict:
    data = json.loads(text)
    if not isinstance(data, dict):
        raise Refused("api.wordpress.org did not answer a list of releases")
    return {v: s for v, s in data.items() if isinstance(v, str) and VERSION.fullmatch(v)}


def targets(installed: str, text: str) -> tuple:
    data = releases(text)
    latest = [v for v, state in data.items() if state == "latest"]
    if len(latest) != 1:
        raise Refused("api.wordpress.org names no single latest release")
    branch = ".".join(installed.split(".")[:2])
    same = [v for v in data if v == branch or v.startswith(branch + ".")]
    return latest[0], max(same + [installed], key=key)


def read_request(path: str) -> tuple:
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        os.unlink(path)
        raise Refused("the request is not a regular file")
    try:
        is_file = stat.S_ISREG(os.fstat(fd).st_mode)
        data = os.read(fd, REQUEST_MAX + 1) if is_file else b""
    finally:
        os.close(fd)
        os.unlink(path)
    if not is_file:
        raise Refused("the request is not a regular file")
    if not data or len(data) > REQUEST_MAX:
        raise Refused("the request is empty or too large")
    try:
        req = json.loads(data)
    except ValueError:
        raise Refused("the request is not JSON")
    if not isinstance(req, dict) or set(req) != REQUEST_FIELDS:
        raise Refused("the request does not have the four fields")
    if req["action"] != "core-update":
        raise Refused("the request is not a core update")
    version, user = req["version"], req["user"]
    if not isinstance(version, str) or not VERSION.fullmatch(version):
        raise Refused("the version of the request is not a WordPress version")
    if not isinstance(user, int) or isinstance(user, bool) or user < 1:
        raise Refused("the user of the request is not a user id")
    return version, user


def write_status(state, frm, to, source, message, log, path) -> None:
    tail = ""
    if os.path.exists(log):
        with open(log, encoding="utf-8", errors="replace") as handle:
            tail = "".join(handle.readlines()[-LOG_LINES:])
    body = {"state": state, "from": frm, "to": to, "source": source,
            "message": message, "time": int(time.time()), "log": tail}
    tmp = path + ".new"
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(body, handle)
    os.replace(tmp, path)


def main(argv: list) -> int:
    command, args = argv[0], argv[1:]
    if command == "targets":
        print("\n".join(targets(args[0], sys.stdin.read())))
    elif command == "newer":
        return 0 if key(args[0]) > key(args[1]) else 1
    elif command == "is-release":
        return 0 if args[0] in releases(sys.stdin.read()) else 1
    elif command == "read-request":
        print("\n".join(str(part) for part in read_request(args[0])))
    elif command == "status":
        write_status(*args)
    else:
        raise Refused(f"unknown command {command}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (Refused, ValueError, IndexError, TypeError) as error:
        print(error, file=sys.stderr)
        sys.exit(2 if not isinstance(error, Refused) else 1)
