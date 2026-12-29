# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Tests for tools/headlamp_check.py: python -m unittest tools.test_headlamp_check
(or, from tools/: python -m unittest test_headlamp_check). No cloud is asked."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import headlamp_check as hc  # noqa: E402

ENVS = {
    "aws": {"CLOUD": "aws", "SECRETS_REGION": "eu-west-1", "CLUSTER": "c1"},
    "azure": {"CLOUD": "azure", "KEY_VAULT_NAME": "kv-client-dev", "CLUSTER": "c1"},
    "gcp": {"CLOUD": "gcp", "GCP_SECRETS_PROJECT": "client-shared", "CLUSTER": "c1"},
    "local": {"CLOUD": "local", "GOM_LOCAL_KUBECONFIG": "/etc/k3s.yaml", "CLUSTER": "c1"},
}
# What each CLI answers when the secret is not there.
MISSING = {
    "aws": (254, "", "An error occurred (ResourceNotFoundException) when calling the DescribeSecret operation"),
    "azure": (1, "", "(SecretNotFound) A secret with (name/id) global-headlamp-oidc was not found in this key vault."),
    "gcp": (1, "", "ERROR: (gcloud.secrets.describe) NOT_FOUND: Secret [projects/1/secrets/gkemanager-global-headlamp-oidc] not found"),
    "local": (0, "", ""),
}
DENIED = {
    "aws": (254, "", "An error occurred (AccessDeniedException) when calling the DescribeSecret operation"),
    "azure": (1, "", "(Forbidden) Caller is not authorized to perform action on resource."),
    "gcp": (1, "", "ERROR: (gcloud.secrets.describe) PERMISSION_DENIED: Permission denied"),
    "local": (1, "", "error: You must be logged in to the server (Unauthorized)"),
}


def answering(answer, seen=None):
    def run(cmd):
        if seen is not None:
            seen.append(cmd)
        return answer
    return run


class HeadlampCheck(unittest.TestCase):
    def test_there_on_every_cloud(self):
        for cloud, env in ENVS.items():
            code, lines = hc.check(env, answering((0, "secret/global-headlamp-oidc\n", "")))
            self.assertEqual(code, 0, cloud)
            self.assertIn("is there", lines[0])

    def test_missing_stops_the_install_and_says_both_ways_on(self):
        for cloud, env in ENVS.items():
            code, lines = hc.check(env, answering(MISSING[cloud]))
            self.assertEqual(code, 1, cloud)
            self.assertTrue(lines[0].startswith("::error::"), cloud)
            self.assertIn("create-headlamp-app", lines[0])
            self.assertIn('"install_headlamp": false in stacks/c1.json', lines[0])
            self.assertIn("Nothing was installed", lines[0])

    def test_no_right_to_look_stops_the_install_and_says_what_is_needed(self):
        for cloud, env in ENVS.items():
            code, lines = hc.check(env, answering(DENIED[cloud]))
            self.assertEqual(code, 1, cloud)
            self.assertTrue(lines[0].startswith("::error::"), cloud)
            self.assertIn(hc.NEEDS[cloud], lines[0])
            self.assertIn(DENIED[cloud][2].splitlines()[-1], lines[0])
            self.assertIn('"install_headlamp": false in stacks/c1.json', lines[0])
            self.assertNotIn("does not exist", lines[0])    # it is not said to be missing

    def test_a_cli_that_is_not_installed_stops_the_install(self):
        def run(cmd):
            raise FileNotFoundError("gcloud")
        code, lines = hc.check(ENVS["gcp"], run)
        self.assertEqual(code, 1)
        self.assertTrue(lines[0].startswith("::error::"))

    def test_a_missing_setting_stops_the_install_and_nothing_is_asked(self):
        for cloud in ENVS:
            seen = []
            code, lines = hc.check({"CLOUD": cloud}, answering((0, "x", ""), seen))
            self.assertEqual((code, seen), (1, []), cloud)
            self.assertTrue(lines[0].startswith("::error::"), cloud)

    def test_a_store_of_its_own_is_not_looked_in(self):
        seen = []
        code, lines = hc.check({**ENVS["aws"], "OIDC_SECRET_STORE": "shared-store"}, answering(MISSING["aws"], seen))
        self.assertEqual((code, seen), (0, []))
        self.assertIn("shared-store", lines[0])

    def test_where_each_cloud_is_asked(self):
        asked = {}
        for cloud, env in ENVS.items():
            seen = []
            hc.check(env, answering((0, "x", ""), seen))
            asked[cloud] = " ".join(seen[0])
        self.assertIn("describe-secret --secret-id /EKSManagerBootstrap/headlamp-oidc --region eu-west-1", asked["aws"])
        self.assertIn("--vault-name kv-client-dev --name global-headlamp-oidc", asked["azure"])
        self.assertIn("secrets describe gkemanager-global-headlamp-oidc --project=client-shared", asked["gcp"])
        self.assertIn("-n gom-local-secrets get secret global-headlamp-oidc --ignore-not-found", asked["local"])

    def test_the_cluster_s_own_region_and_project_when_no_other_is_named(self):
        seen = []
        hc.check({"CLOUD": "aws", "AWS_REGION_INPUT": "eu-west-2"}, answering((0, "x", ""), seen))
        hc.check({"CLOUD": "gcp", "GCP_PROJECT": "client-dev"}, answering((0, "x", ""), seen))
        self.assertIn("eu-west-2", seen[0])
        self.assertIn("--project=client-dev", seen[1])

    def test_the_document_is_never_read(self):
        for cloud, env in ENVS.items():
            seen = []
            hc.check(env, answering((0, "x", ""), seen))
            text = " ".join(seen[0])
            for reads in ("get-secret-value", "versions access", "--query value", "-o json", "-o yaml"):
                self.assertNotIn(reads, text, cloud)

    def test_an_unknown_cloud_stops_the_install(self):
        code, lines = hc.check({"CLOUD": "mars"}, answering((0, "", "")))
        self.assertEqual(code, 1)
        self.assertTrue(lines[0].startswith("::error::"))


if __name__ == "__main__":
    unittest.main()
