# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Tests for examples/k3s/check-cluster.py: Argo CD's copy of the GitHub App
is put in step with the secret store. kubectl is a stand-in.

    python3 -m unittest tools/test_k3s_check_cluster.py
"""
import base64
import importlib.util
import json
import unittest
from pathlib import Path
from unittest import mock

_path = Path(__file__).resolve().parent.parent / "examples" / "k3s" / "check-cluster.py"
_spec = importlib.util.spec_from_file_location("check_cluster", _path)
cc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cc)


def b64(text):
    return base64.b64encode(text.encode()).decode()


def store(app="1", installation="22", key="KEY"):
    """The store's Secret as kubectl shows it: base64 of a base64 value."""
    return {"data.githubAppID": b64(b64(app)), "data.githubAppInstallationID": b64(b64(installation)),
            "data.githubAppPrivateKey": b64(b64(key)), "data.url": b64(b64("https://github.com/o/cd.git"))}


def copy(app="1", installation="22", key="KEY"):
    return {"githubAppID": b64(app), "githubAppInstallationID": b64(installation),
            "githubAppPrivateKey": b64(key), "type": b64("git")}


class Kubectl:
    """Answers the calls sync_argocd_copy makes, and keeps what it was sent."""

    def __init__(self, store_data, copy_data, external_secret=False, write_fails=False):
        self.store, self.copy = store_data, copy_data
        self.external_secret, self.write_fails = external_secret, write_fails
        self.calls, self.applied = [], None

    def __call__(self, cmd, stdin=None, timeout=60):
        self.calls.append(cmd)
        if cmd[1:3] == ["get", "secret"]:
            data = self.store if cmd[3] == cc.SECRET_NAME else self.copy
            return 0, ("" if data is None else json.dumps({"data": data})), ""
        if cmd[1] == "get" and cmd[2].startswith("externalsecrets"):
            if self.external_secret:
                return 0, "externalsecret.external-secrets.io/repo-secret", ""
            return 1, "", "error: the server doesn't have a resource type \"externalsecrets\""
        if cmd[1] == "annotate":
            self.copy = copy(installation="33")  # External Secrets writes it
            return 0, "annotated", ""
        if cmd[1] == "apply":
            if self.write_fails:
                return 1, "", "forbidden"
            self.applied = json.loads(stdin)
            return 0, "applied", ""
        raise AssertionError(f"unexpected call: {cmd}")


class SyncArgocdCopy(unittest.TestCase):
    def run_sync(self, kubectl):
        with mock.patch.object(cc.app_tools, "run", kubectl), mock.patch.object(cc.time, "sleep", lambda _: None), \
                mock.patch("builtins.print"):
            return cc.sync_argocd_copy(["kubectl"], "gom-local-secrets")

    def test_in_step_changes_nothing(self):
        k = Kubectl(store(), copy())
        self.assertEqual(self.run_sync(k), "")
        self.assertEqual(len(k.calls), 2)

    def test_no_argocd_yet_changes_nothing(self):
        k = Kubectl(store(), None)
        self.assertEqual(self.run_sync(k), "")

    def test_no_app_yet_changes_nothing(self):
        k = Kubectl(None, copy())
        self.assertEqual(self.run_sync(k), "")

    def test_store_not_whole_changes_nothing(self):
        broken = store()
        del broken["data.githubAppPrivateKey"]
        k = Kubectl(broken, copy(installation="11"))
        self.assertEqual(self.run_sync(k), "")
        self.assertIsNone(k.applied)

    def test_before_the_stack_the_copy_is_written_from_the_store(self):
        k = Kubectl(store(app="9", installation="33", key="NEW"), copy())
        self.assertEqual(self.run_sync(k), "written")
        self.assertEqual(k.applied["metadata"], {"name": "repo-secret", "namespace": "argocd"})
        self.assertEqual(k.applied["data"], {"githubAppID": b64("9"), "githubAppInstallationID": b64("33"),
                                             "githubAppPrivateKey": b64("NEW")})

    def test_the_key_is_never_an_argument(self):
        k = Kubectl(store(key="NEWKEY"), copy())
        self.run_sync(k)
        for cmd in k.calls:
            self.assertNotIn(b64("NEWKEY"), " ".join(cmd))

    def test_with_external_secrets_it_is_asked_and_nothing_is_written(self):
        k = Kubectl(store(installation="33"), copy(), external_secret=True)
        self.assertEqual(self.run_sync(k), "asked")
        self.assertIsNone(k.applied)
        self.assertTrue(any(c[1] == "annotate" for c in k.calls))

    def test_a_failed_write_is_a_problem(self):
        k = Kubectl(store(installation="33"), copy(), write_fails=True)
        with self.assertRaises(cc.app_tools.Fail):
            self.run_sync(k)


if __name__ == "__main__":
    unittest.main()
