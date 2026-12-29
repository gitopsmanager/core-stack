# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Tests for tools/arc_check.py: python -m unittest tools.test_arc_check
(or, from tools/: python -m unittest test_arc_check). No cloud is asked."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import arc_check as ac  # noqa: E402
from test_headlamp_check import DENIED, MISSING, answering  # noqa: E402

NAME = "global-arc-global-arc-runner-client"
ENVS = {
    "aws": {"CLOUD": "aws", "SECRETS_REGION": "eu-west-1", "CLUSTER": "c1", "GITHUB_ORG": "client"},
    "azure": {"CLOUD": "azure", "KEY_VAULT_NAME": "kv-client-dev", "CLUSTER": "c1", "GITHUB_ORG": "client"},
    "gcp": {"CLOUD": "gcp", "GCP_SECRETS_PROJECT": "client-shared", "CLUSTER": "c1", "GITHUB_ORG": "client"},
    "local": {"CLOUD": "local", "GOM_LOCAL_KUBECONFIG": "/etc/k3s.yaml", "CLUSTER": "c1", "GITHUB_ORG": "client"},
}


class ArcCheck(unittest.TestCase):
    def test_asks_for_the_name_the_runner_sets_read(self):
        # components/arc-runner-sets/templates/_helpers.tpl, gom-arc.githubAppRemoteKey
        want = {"aws": f"/EKSManager/{NAME}", "azure": NAME, "gcp": f"gkemanager-{NAME}", "local": NAME}
        for cloud, env in ENVS.items():
            cmd, where = ac.lookup(env)
            self.assertIn(want[cloud], cmd, cloud)
            self.assertIn(want[cloud], where, cloud)

    def test_the_organisation_is_read_in_lower_case(self):
        cmd, where = ac.lookup(dict(ENVS["gcp"], GITHUB_ORG="Client"))
        self.assertIn(f"gkemanager-{NAME}", cmd)

    def test_there_on_every_cloud(self):
        for cloud, env in ENVS.items():
            code, lines = ac.check(env, answering((0, f"secret/{NAME}\n", "")))
            self.assertEqual(code, 0, cloud)
            self.assertIn("is there", lines[0])

    def test_missing_stops_the_install_and_says_the_ways_on(self):
        for cloud, env in ENVS.items():
            code, lines = ac.check(env, answering(MISSING[cloud]))
            self.assertEqual(code, 1, cloud)
            self.assertTrue(lines[0].startswith("::error::"), cloud)
            self.assertIn("a GitHub App of your own", lines[0])
            self.assertIn("SaaS product", lines[0])
            self.assertIn('"install_arc": false in stacks/c1.json', lines[0])
            self.assertIn("Nothing was installed", lines[0])

    def test_google_cloud_names_the_bootstrap_step(self):
        code, lines = ac.check(ENVS["gcp"], answering(MISSING["gcp"]))
        self.assertIn("bash scripts/create-apps.sh --org client --project client-shared --arc-secret-only",
                      lines[0])
        for cloud in ("aws", "azure", "local"):
            code, lines = ac.check(ENVS[cloud], answering(MISSING[cloud]))
            self.assertNotIn("create-apps.sh", lines[0], cloud)

    def test_a_local_cluster_names_the_setup(self):
        code, lines = ac.check(ENVS["local"], answering(MISSING["local"]))
        self.assertIn("bash examples/k3s/setup.sh --replace-app", lines[0])

    def test_no_right_to_look_stops_the_install_and_says_what_is_needed(self):
        for cloud, env in ENVS.items():
            code, lines = ac.check(env, answering(DENIED[cloud]))
            self.assertEqual(code, 1, cloud)
            self.assertIn("could not be told", lines[0])
            self.assertIn(ac.NEEDS[cloud], lines[0])
            self.assertNotIn("does not exist", lines[0])

    def test_no_organisation_cannot_be_looked_for(self):
        for org in ("", "https://github.com/client", "a b"):
            seen = []
            code, lines = ac.check(dict(ENVS["gcp"], GITHUB_ORG=org), answering((0, "x", ""), seen))
            self.assertEqual(code, 1, org)
            self.assertIn("github_org", lines[0])
            self.assertEqual(seen, [], "nothing is asked with a name that cannot be one")

    def test_a_missing_setting_cannot_be_looked_for(self):
        for cloud, key in (("aws", "SECRETS_REGION"), ("azure", "KEY_VAULT_NAME"),
                           ("gcp", "GCP_SECRETS_PROJECT"), ("local", "GOM_LOCAL_KUBECONFIG")):
            env = dict(ENVS[cloud])
            del env[key]
            code, lines = ac.check(env, answering((0, "x", "")))
            self.assertEqual(code, 1, cloud)
            self.assertIn("could not be looked for", lines[0])

    def test_a_cli_that_is_not_there(self):
        def run(cmd):
            raise OSError("gcloud: not found")
        code, lines = ac.check(ENVS["gcp"], run)
        self.assertEqual(code, 1)
        self.assertIn("gcloud: not found", lines[0])

    def test_nothing_of_the_document_is_printed(self):
        code, lines = ac.check(ENVS["gcp"], answering((0, "SECRET-TEXT", "")))
        self.assertNotIn("SECRET-TEXT", "\n".join(lines))


if __name__ == "__main__":
    unittest.main()
