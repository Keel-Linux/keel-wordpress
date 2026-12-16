"""Unit tests of overlay/usr/lib/keel-wordpress/update-helper.py (decision 0107).

Run by tests/update-helper.bats with the standard library only:
    python3 -m unittest discover -s tests -p 'test_update_helper.py'
Coverage (COVERAGE.md): python3 -m coverage run --branch -m unittest ...
"""
import importlib.util
import io
import json
import os
import pathlib
import tempfile
import unittest
from unittest import mock

HELPER = pathlib.Path(__file__).resolve().parent.parent / "overlay/usr/lib/keel-wordpress/update-helper.py"
spec = importlib.util.spec_from_file_location("update_helper", HELPER)
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)

RELEASES = json.dumps({"7.0.9": "insecure", "7.1": "outdated", "7.1.4": "outdated",
                       "7.1.5": "outdated", "7.2": "latest", "trunk": "latest"})
GOOD = {"action": "core-update", "version": "7.2", "user": 1, "time": 1765800000}


class Targets(unittest.TestCase):
    def test_latest_and_latest_of_the_branch(self):
        self.assertEqual(helper.targets("7.1.4", RELEASES), ("7.2", "7.1.5"))

    def test_a_branch_with_no_newer_release_gives_the_installed_one(self):
        self.assertEqual(helper.targets("6.9.1", RELEASES), ("7.2", "6.9.1"))

    def test_names_that_are_not_versions_are_ignored(self):
        # "trunk": "latest" would otherwise make two latest releases
        self.assertEqual(helper.targets("7.2", RELEASES)[0], "7.2")

    def test_no_single_latest_release_is_refused(self):
        with self.assertRaisesRegex(helper.Refused, "no single latest"):
            helper.targets("7.1.4", json.dumps({"7.1.4": "outdated"}))
        with self.assertRaisesRegex(helper.Refused, "no single latest"):
            helper.targets("7.1.4", json.dumps({"7.1.4": "latest", "7.2": "latest"}))

    def test_an_answer_that_is_not_a_mapping_is_refused(self):
        with self.assertRaisesRegex(helper.Refused, "list of releases"):
            helper.targets("7.1.4", "[]")

    def test_ten_is_newer_than_nine(self):
        self.assertGreater(helper.key("7.10"), helper.key("7.9"))


class Follow(unittest.TestCase):
    """The replica takes the primary's version only when it is newer, not
    insecure, and the newest of its branch or the latest (security review
    of 0107: a plugin can write any value into the option)."""

    def test_the_latest_release(self):
        self.assertIsNone(helper.follow_ok("7.2", "7.1.4", RELEASES))

    def test_the_newest_of_its_branch(self):
        self.assertIsNone(helper.follow_ok("7.1.5", "7.1.4", RELEASES))

    def test_an_older_release_is_refused(self):
        with self.assertRaisesRegex(helper.Refused, "not newer"):
            helper.follow_ok("7.0.9", "7.1.4", RELEASES)

    def test_an_insecure_release_is_refused(self):
        data = json.dumps({"7.1.4": "outdated", "7.1.5": "insecure", "7.2": "latest"})
        with self.assertRaisesRegex(helper.Refused, "insecure"):
            helper.follow_ok("7.1.5", "7.1.4", data)

    def test_a_release_that_is_not_the_newest_of_its_branch_is_refused(self):
        data = json.dumps({"7.1.4": "outdated", "7.1.5": "outdated", "7.1.6": "outdated", "7.2": "latest"})
        with self.assertRaisesRegex(helper.Refused, "not the newest"):
            helper.follow_ok("7.1.5", "7.1.4", data)

    def test_an_unknown_release_is_refused(self):
        with self.assertRaisesRegex(helper.Refused, "not a release"):
            helper.follow_ok("7.9", "7.1.4", RELEASES)


class Request(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = os.path.join(self.dir.name, "core-update.json")

    def tearDown(self):
        self.dir.cleanup()

    def write(self, data):
        with open(self.path, "wb") as handle:
            handle.write(data if isinstance(data, bytes) else json.dumps(data).encode())

    def refused(self, reason):
        with self.assertRaisesRegex(helper.Refused, reason):
            helper.read_request(self.path)
        self.assertFalse(os.path.lexists(self.path), "the request must be removed")

    def test_a_valid_request(self):
        self.write(GOOD)
        self.assertEqual(helper.read_request(self.path), ("7.2", 1))
        self.assertFalse(os.path.exists(self.path))

    def test_a_link_is_not_followed(self):
        target = os.path.join(self.dir.name, "shadow")
        with open(target, "w") as handle:
            json.dump(GOOD, handle)
        os.symlink(target, self.path)
        self.refused("not a regular file")
        self.assertTrue(os.path.exists(target))

    def test_a_directory_is_refused_and_removed(self):
        os.makedirs(os.path.join(self.path, "deep"))
        self.refused("not a regular file")

    def test_a_fifo_is_refused_and_removed(self):
        os.mkfifo(self.path)
        self.refused("not a regular file")

    def test_empty_and_too_large(self):
        self.write(b"")
        self.refused("empty or too large")
        self.write(b"x" * 1025)
        self.refused("empty or too large")

    def test_not_json(self):
        self.write(b"not json")
        self.refused("not JSON")

    def test_fields(self):
        self.write(["core-update"])
        self.refused("four fields")
        self.write({**GOOD, "file": "/etc/shadow"})
        self.refused("four fields")
        self.write({k: v for k, v in GOOD.items() if k != "time"})
        self.refused("four fields")

    def test_action(self):
        self.write({**GOOD, "action": "plugin-update"})
        self.refused("not a core update")

    def test_version(self):
        for bad in ("7.2; rm -rf /", "../7.2", "7", "7.2.1.1", "1000.1", 7.2, None):
            self.write({**GOOD, "version": bad})
            self.refused("not a WordPress version")

    def test_user(self):
        for bad in ("1", True, 0, -1, 1.5, None):
            self.write({**GOOD, "user": bad})
            self.refused("not a user id")


class Status(unittest.TestCase):
    def test_status_with_the_tail_of_the_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            log = os.path.join(tmp, "update.log")
            with open(log, "w") as handle:
                handle.write("".join(f"line {n}\n" for n in range(40)))
            path = os.path.join(tmp, "status.json")
            helper.write_status("done", "7.1.4", "7.2", "ssh", "", log, path)
            body = json.load(open(path))
            self.assertEqual(body["state"], "done")
            self.assertEqual(body["to"], "7.2")
            self.assertTrue(body["log"].startswith("line 10\n"))
            self.assertFalse(os.path.exists(path + ".new"))
            self.assertEqual(os.stat(path).st_mode & 0o777, 0o640)

    def test_status_with_no_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "status.json")
            helper.write_status("refused", "7.1.4", "", "panel", "why", os.path.join(tmp, "none"), path)
            self.assertEqual(json.load(open(path))["log"], "")


class Main(unittest.TestCase):
    def run_main(self, argv, stdin=""):
        out = io.StringIO()
        with mock.patch.object(helper.sys, "stdin", io.StringIO(stdin)), \
                mock.patch.object(helper.sys, "stdout", out):
            code = helper.main(argv)
        return code, out.getvalue()

    def test_targets(self):
        self.assertEqual(self.run_main(["targets", "7.1.4"], RELEASES), (0, "7.2\n7.1.5\n"))

    def test_newer(self):
        self.assertEqual(self.run_main(["newer", "7.2", "7.1.5"])[0], 0)
        self.assertEqual(self.run_main(["newer", "7.1.5", "7.2"])[0], 1)
        self.assertEqual(self.run_main(["newer", "7.2", "7.2"])[0], 1)


    def test_read_request(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "r.json")
            with open(path, "w") as handle:
                json.dump(GOOD, handle)
            self.assertEqual(self.run_main(["read-request", path]), (0, "7.2\n1\n"))

    def test_status(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "s.json")
            self.assertEqual(self.run_main(["status", "done", "a", "b", "c", "d", "/none", path])[0], 0)
            self.assertTrue(os.path.exists(path))

    def test_follow_ok(self):
        self.assertEqual(self.run_main(["follow-ok", "7.2", "7.1.4"], RELEASES)[0], 0)

    def test_unknown_command(self):
        with self.assertRaisesRegex(helper.Refused, "unknown command"):
            helper.main(["everything"])


if __name__ == "__main__":
    unittest.main()
