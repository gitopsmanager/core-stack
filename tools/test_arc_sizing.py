# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""components/arc-runner-sets/pre-render.py against the chart's own values.

    python3 -m unittest tools/test_arc_sizing.py
"""
import importlib.util
import os
import shutil
import tempfile
import unittest

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHART = os.path.join(ROOT, "components", "arc-runner-sets")
spec = importlib.util.spec_from_file_location("arc_pre_render", os.path.join(CHART, "pre-render.py"))
pre = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pre)

RELEASE = "arc-client-build-runner"


class Sizing(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        for n in ("values.yaml", "values-subscription.yaml", "values-azure.yaml"):
            if os.path.isfile(os.path.join(CHART, n)):
                shutil.copyfile(os.path.join(CHART, n), os.path.join(self.d, n))

    def tearDown(self):
        shutil.rmtree(self.d)

    def env(self, kind):
        return {"VALUES_DIR": self.d, "RELEASE": RELEASE, "CLOUD": "azure", "ENVIRONMENT": "dev",
                "CLUSTER": "client-dev", "SET_VALUES": f"instance.org=client\ninstance.kind={kind}\n"}

    def client_file(self, doc):
        with open(os.path.join(self.d, f"values.{RELEASE}.yaml"), "w", encoding="utf-8") as f:
            yaml.safe_dump(doc, f)

    def staged(self):
        with open(os.path.join(self.d, f"values.{RELEASE}.yaml"), encoding="utf-8") as f:
            return yaml.safe_load(f)

    def test_build_sizes_by_name_keep_the_rest(self):
        self.client_file({"other": {"kept": True}, "sizing": {
            "containers": {"runner": {"requests": {"cpu": "750m", "memory": "2000Mi"}},
                           "buildkitd": {"limits": {"cpu": "4000m"}}},
            "buildkitVolumeSize": "200Gi"}})
        pre.main(self.env("build"))
        doc = self.staged()
        self.assertEqual(doc["other"], {"kept": True})
        spec = doc["build"]["template"]["spec"]
        by = {c["name"]: c for c in spec["containers"]}
        self.assertEqual(list(by), ["runner", "buildkitd"])
        self.assertEqual(by["runner"]["resources"]["requests"], {"cpu": "750m", "memory": "2000Mi"})
        self.assertEqual(by["runner"]["resources"]["limits"], {"memory": "8000Mi", "cpu": "2000m"})  # ours, kept
        self.assertEqual(by["buildkitd"]["resources"]["limits"]["cpu"], "4000m")
        self.assertIn("securityContext", by["buildkitd"])  # the rest of the container is ours
        vol = [v for v in spec["volumes"] if v["name"] == "buildkit-ephemeral"][0]
        claim = vol["ephemeral"]["volumeClaimTemplate"]["spec"]
        self.assertEqual(claim["resources"]["requests"]["storage"], "200Gi")
        self.assertEqual(claim["storageClassName"], "default")
        self.assertEqual(len(spec["volumes"]), 6)

    def test_deploy_runner(self):
        self.client_file({"sizing": {"containers": {"runner": {"limits": {"memory": "1Gi"}}}}})
        lists = pre.main(self.env("deploy"))
        self.assertEqual(list(lists), ["containers"])
        c = self.staged()["deploy"]["template"]["spec"]["containers"][0]
        self.assertEqual(c["resources"]["limits"], {"memory": "1Gi", "cpu": "400m"})
        self.assertEqual(c["env"][0]["name"], "ENV_MAP")

    def test_nothing_for_shared_release_or_no_sizing(self):
        env = self.env("build")
        env["SET_VALUES"] = "shared.enabled=true\n"
        self.assertIsNone(pre.main(env))
        self.assertIsNone(pre.main(self.env("build")))
        self.assertFalse(os.path.exists(os.path.join(self.d, f"values.{RELEASE}.yaml")))

    def test_refusals(self):
        for doc in ({"sizing": {"containers": {"buildkitd": {"limits": {"cpu": "1"}}}}},   # deploy has none
                    {"sizing": {"buildkitVolumeSize": "100Gi"}},                          # deploy has no volume
                    {"sizing": {"containers": {"runner": {"limits": {"cpu": "lots"}}}}},
                    {"sizing": {"containers": {"runner": {"limit": {"cpu": "1"}}}}},
                    {"sizing": {"cpus": 2}}):
            self.client_file(doc)
            with self.assertRaises(SystemExit, msg=doc):
                pre.main(self.env("deploy"))


if __name__ == "__main__":
    unittest.main()
