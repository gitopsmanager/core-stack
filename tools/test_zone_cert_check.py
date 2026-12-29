# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Tests for tools/zone_cert_check.py: python -m unittest tools.test_zone_cert_check
(or, from tools/: python -m unittest test_zone_cert_check). No cloud is asked."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import zone_cert_check as zc  # noqa: E402
from test_headlamp_check import DENIED, MISSING, answering  # noqa: E402

NAME = "gce-dev-dns-zone-certs"
ENVS = {
    "aws": {"CLOUD": "aws", "SECRETS_REGION": "eu-west-1", "ZONE_PREFIX": "gce-dev"},
    "azure": {"CLOUD": "azure", "KEY_VAULT_NAME": "kv-client-dev", "ZONE_PREFIX": "gce-dev"},
    "gcp": {"CLOUD": "gcp", "GCP_SECRETS_PROJECT": "client-shared", "ZONE_PREFIX": "gce-dev"},
    "local": {"CLOUD": "local", "GOM_LOCAL_KUBECONFIG": "/etc/k3s.yaml", "ZONE_PREFIX": "gce-dev"},
}


class ZoneCertCheck(unittest.TestCase):
    def test_asks_for_the_name_the_components_read(self):
        # components/traefik/values.yaml, zoneCert.remoteKey
        want = {"aws": f"/EKSManagerZones/{NAME}", "azure": NAME, "gcp": f"gkemanagerzones-{NAME}", "local": NAME}
        for cloud, env in ENVS.items():
            cmd, where = zc.lookup(env)
            self.assertIn(want[cloud], cmd, cloud)
            self.assertIn(want[cloud], where, cloud)

    def test_there_on_every_cloud(self):
        for cloud, env in ENVS.items():
            code, lines = zc.check(env, answering((0, f"secret/{NAME}\n", "")))
            self.assertEqual(code, 0, cloud)
            self.assertIn("is there", lines[0])

    def test_missing_stops_the_install_and_says_the_ways_on(self):
        for cloud, env in ENVS.items():
            code, lines = zc.check(env, answering(MISSING[cloud]))
            self.assertEqual(code, 1, cloud)
            self.assertTrue(lines[0].startswith("::error::"), cloud)
            self.assertIn("Nothing was installed", lines[0])
        for cloud in ("aws", "azure", "gcp"):
            _, lines = zc.check(ENVS[cloud], answering(MISSING[cloud]))
            self.assertIn("Let's Encrypt job", lines[0])
            self.assertIn("a certificate of your own", lines[0])
        _, lines = zc.check(ENVS["local"], answering(MISSING["local"]))
        self.assertIn("examples/k3s/setup.sh", lines[0])

    def test_no_right_to_look_warns_and_goes_on(self):
        for cloud, env in ENVS.items():
            code, lines = zc.check(env, answering(DENIED[cloud]))
            self.assertEqual(code, 0, cloud)
            self.assertTrue(lines[0].startswith("::warning::"), cloud)
            self.assertIn(zc.NEEDS[cloud], lines[0])
            self.assertIn("The install goes on", lines[0])

    def test_a_setting_that_is_not_there_warns_and_goes_on(self):
        for cloud, key in (("aws", "SECRETS_REGION"), ("azure", "KEY_VAULT_NAME"),
                           ("gcp", "GCP_SECRETS_PROJECT"), ("local", "GOM_LOCAL_KUBECONFIG"),
                           ("gcp", "ZONE_PREFIX")):
            env = dict(ENVS[cloud])
            del env[key]
            seen = []
            code, lines = zc.check(env, answering((0, "x", ""), seen))
            self.assertEqual(code, 0, key)
            self.assertTrue(lines[0].startswith("::warning::"), key)
            self.assertEqual(seen, [])

    def test_a_cli_that_is_not_there_warns_and_goes_on(self):
        def run(cmd):
            raise OSError("gcloud: not found")
        code, lines = zc.check(ENVS["gcp"], run)
        self.assertEqual(code, 0)
        self.assertIn("gcloud: not found", lines[0])

    def test_nothing_of_the_document_is_printed(self):
        code, lines = zc.check(ENVS["gcp"], answering((0, "SECRET-TEXT", "")))
        self.assertNotIn("SECRET-TEXT", "\n".join(lines))


if __name__ == "__main__":
    unittest.main()
