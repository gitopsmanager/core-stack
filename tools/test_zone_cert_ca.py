# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Tests for tools/zone_cert_ca.py: python -m unittest tools.test_zone_cert_ca
(or, from tools/: python -m unittest test_zone_cert_ca). No cloud is asked."""
import base64
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import zone_cert_ca as ca  # noqa: E402
from test_headlamp_check import answering  # noqa: E402
from test_zone_cert_check import ENVS, NAME  # noqa: E402

PEM = "-----BEGIN CERTIFICATE-----\nMIIBfakefakefake\n-----END CERTIFICATE-----"
KEY = "-----BEGIN PRIVATE KEY-----\nMIIEsecretsecret\n-----END PRIVATE KEY-----"
DOC = json.dumps({"tls.crt": PEM, "tls.key": KEY, "ca.crt": PEM + "\n"})


def stored(cloud, doc=DOC, pem=PEM):
    """What each cloud's command prints for the document."""
    if cloud == "local":
        return 0, base64.b64encode(pem.encode()).decode(), ""
    return 0, doc + "\n", ""


class ZoneCertCa(unittest.TestCase):
    def test_reads_the_document_the_components_read(self):
        want = {"aws": f"/EKSManagerZones/{NAME}", "azure": NAME, "gcp": f"gkemanagerzones-{NAME}", "local": NAME}
        for cloud, env in ENVS.items():
            cmd, where = ca.lookup(env)
            self.assertTrue(any(want[cloud] in part for part in cmd), cloud)
            self.assertIn(want[cloud], where, cloud)

    def test_the_authority_is_handed_over_on_every_cloud(self):
        for cloud, env in ENVS.items():
            pem, lines = ca.find(env, answering(stored(cloud)))
            self.assertEqual(pem, PEM, cloud)
            self.assertIn("was read from", lines[0])

    def test_nothing_of_the_private_key_is_printed_or_returned(self):
        for cloud, env in ENVS.items():
            pem, lines = ca.find(env, answering(stored(cloud)))
            self.assertNotIn("PRIVATE KEY", pem + "\n".join(lines), cloud)
            self.assertNotIn("MIIEsecretsecret", pem + "\n".join(lines), cloud)

    def test_a_private_key_stored_as_the_authority_is_refused(self):
        doc = json.dumps({"tls.crt": PEM, "tls.key": KEY, "ca.crt": PEM + "\n" + KEY})
        for cloud, env in ENVS.items():
            pem, lines = ca.find(env, answering(stored(cloud, doc=doc, pem=PEM + "\n" + KEY)))
            self.assertEqual(pem, "", cloud)
            self.assertIn("holds a private key", lines[0])
            self.assertNotIn("MIIEsecretsecret", lines[0])

    def test_no_ca_crt_goes_on_without_one(self):
        doc = json.dumps({"tls.crt": PEM, "tls.key": KEY})
        for cloud in ("aws", "azure", "gcp"):
            pem, lines = ca.find(ENVS[cloud], answering((0, doc, "")))
            self.assertEqual(pem, "", cloud)
            self.assertIn("has no ca.crt", lines[0])
        pem, lines = ca.find(ENVS["local"], answering((0, "", "")))
        self.assertEqual(pem, "")

    def test_what_is_not_a_certificate_is_not_handed_over(self):
        for text in ("not json", json.dumps(["a"]), json.dumps({"ca.crt": "hello"})):
            pem, lines = ca.find(ENVS["gcp"], answering((0, text, "")))
            self.assertEqual(pem, "", text)
            self.assertTrue(lines[0].startswith("::notice::"))

    def test_refused_never_stops_the_run_and_says_what_is_needed(self):
        for cloud, env in ENVS.items():
            pem, lines = ca.find(env, answering((1, "", "PERMISSION_DENIED: no")))
            self.assertEqual(pem, "", cloud)
            self.assertIn(ca.NEEDS[cloud], lines[0])
            self.assertIn("goes on", lines[0])

    def test_no_zone_prefix_is_not_asked(self):
        seen = []
        pem, lines = ca.find({"CLOUD": "gcp", "GCP_SECRETS_PROJECT": "p"}, answering((0, DOC, ""), seen))
        self.assertEqual((pem, seen), ("", []))

    def test_the_output_keeps_every_line(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "out")
            ca.write_output(path, "ca", PEM)
            ca.write_output(path, "ca", "")
            text = open(path, encoding="utf-8").read()
        self.assertEqual(text, f"ca<<GOM_ZONE_CA_END\n{PEM}\nGOM_ZONE_CA_END\nca<<GOM_ZONE_CA_END\n\nGOM_ZONE_CA_END\n")


if __name__ == "__main__":
    unittest.main()
