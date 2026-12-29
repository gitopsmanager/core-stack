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



class RunnersKubectl:
    """The secret store for sync_runners_copy: the CD App, and maybe the copy."""

    def __init__(self, store_data, runners=None, write_fails=False):
        self.store, self.runners, self.write_fails = store_data, runners, write_fails
        self.calls, self.applied = [], None

    def __call__(self, cmd, stdin=None, timeout=60):
        self.calls.append(cmd)
        if cmd[1:3] == ["get", "secret"]:
            data = self.store if cmd[3] == cc.SECRET_NAME else self.runners
            return 0, ("" if data is None else json.dumps({"data": data})), ""
        if cmd[1] == "apply":
            if self.write_fails:
                return 1, "", "forbidden"
            self.applied = json.loads(stdin)
            return 0, "applied", ""
        raise AssertionError(f"unexpected call: {cmd}")


ORG_APP = {"slug": "core-stack-k3s-client", "owner": {"login": "Client", "type": "Organization"},
           "permissions": {"contents": "write", "organization_self_hosted_runners": "write"}}
COPY_NAME = "global-arc-global-arc-runner-client"


class SyncRunnersCopy(unittest.TestCase):
    def run_sync(self, kubectl, app):
        printed = []
        with mock.patch.object(cc.app_tools, "run", kubectl), mock.patch.object(cc, "app_jwt", lambda *a: "jwt"), \
                mock.patch.object(cc.app_tools, "github", lambda *a, **k: app), \
                mock.patch("builtins.print", lambda *a, **k: printed.append(" ".join(map(str, a)))):
            return cc.sync_runners_copy(["kubectl"], "gom-local-secrets", "openssl", "k3s-local"), "\n".join(printed)

    def test_an_organizations_app_is_stored_as_the_runner_set_reads_it(self):
        k = RunnersKubectl(store(app="7", installation="22", key="KEY"))
        done, said = self.run_sync(k, ORG_APP)
        self.assertEqual(done, "written")
        self.assertEqual(k.applied["metadata"], {"name": COPY_NAME, "namespace": "gom-local-secrets"})
        # components/arc-runner-sets reads data.<key> and base64-decodes it.
        self.assertEqual({key: base64.b64decode(value).decode() for key, value in k.applied["stringData"].items()},
                         {"data.github_app_id": "7", "data.github_app_installation_id": "22",
                          "data.github_app_private_key": "KEY", "data.github_org_url": "https://github.com/Client"})
        self.assertIn('"install_arc": true and "github_org": "client"', said)

    def test_the_key_is_never_an_argument_or_printed(self):
        k = RunnersKubectl(store(key="SECRETKEY"))
        _, said = self.run_sync(k, ORG_APP)
        self.assertNotIn("SECRETKEY", json.dumps(k.calls) + said)
        self.assertNotIn(b64("SECRETKEY"), json.dumps(k.calls) + said)

    def test_in_step_is_kept(self):
        have = {"data.github_app_id": b64(b64("1")), "data.github_app_installation_id": b64(b64("22")),
                "data.github_app_private_key": b64(b64("KEY")),
                "data.github_org_url": b64(b64("https://github.com/Client"))}
        k = RunnersKubectl(store(), runners=have)
        self.assertEqual(self.run_sync(k, ORG_APP)[0], "kept")
        self.assertIsNone(k.applied)

    def test_a_new_installation_is_written_into_the_copy(self):
        have = {"data.github_app_id": b64(b64("1")), "data.github_app_installation_id": b64(b64("11")),
                "data.github_app_private_key": b64(b64("KEY")),
                "data.github_org_url": b64(b64("https://github.com/Client"))}
        k = RunnersKubectl(store(installation="22"), runners=have)
        self.assertEqual(self.run_sync(k, ORG_APP)[0], "written")

    def test_a_personal_account_stores_nothing(self):
        k = RunnersKubectl(store())
        done, said = self.run_sync(k, dict(ORG_APP, owner={"login": "someone", "type": "User"}))
        self.assertEqual(done, "")
        self.assertIsNone(k.applied)
        self.assertIn("personal account", said)

    def test_an_app_without_the_permission_stores_nothing(self):
        k = RunnersKubectl(store())
        done, said = self.run_sync(k, dict(ORG_APP, permissions={"contents": "write"}))
        self.assertEqual(done, "")
        self.assertIsNone(k.applied)
        self.assertIn("--replace-app", said)

    def test_no_app_stores_nothing_and_asks_github_nothing(self):
        k = RunnersKubectl(None)
        self.assertEqual(self.run_sync(k, None)[0], "")
        self.assertEqual(len(k.calls), 1)

    def test_a_failed_write_is_a_problem(self):
        k = RunnersKubectl(store(), write_fails=True)
        with self.assertRaises(cc.app_tools.Fail):
            self.run_sync(k, ORG_APP)


class AppManifest(unittest.TestCase):
    TEMPLATE = {"name": "x", "default_permissions": {"contents": "write", "metadata": "read"}}

    def test_an_organization_app_may_register_runners(self):
        m = cc.app_tools.build_manifest(self.TEMPLATE, "n", "http://127.0.0.1:1/callback", "client")
        self.assertEqual(m["default_permissions"], {"contents": "write", "metadata": "read",
                                                    "organization_self_hosted_runners": "write"})
        self.assertNotIn("organization_self_hosted_runners", self.TEMPLATE["default_permissions"])

    def test_a_personal_app_is_as_the_file_says(self):
        m = cc.app_tools.build_manifest(self.TEMPLATE, "n", "http://127.0.0.1:1/callback")
        self.assertEqual(m["default_permissions"], self.TEMPLATE["default_permissions"])

if __name__ == "__main__":
    unittest.main()
