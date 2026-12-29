# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
import argparse
import json
import os
import sys
import tempfile
import unittest

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import arc_instances as ai  # noqa: E402


def args(**kw):
    d = dict(cd_root="", cluster="use-dev-eks1", cloud="aws", mode="add", org="client", zone_prefix="use-dev",
             arc_push_client_id="", instances="", build_name="", deploy_name="", group="", build_available=True,
             environment="dev", dns_zone="dev.example.com", container_registry="registry.example.com/client")
    d.update(kw)
    return argparse.Namespace(**d)


class ArcInstancesTest(unittest.TestCase):
    def test_release_names(self):
        self.assertEqual(ai.release("client", "aws-linux-self-hosted-build-runner"),
                         "arc-client-aws-linux-self-hosted-build-runner")
        # Past 53: cut and hashed. The GUI's ArcInstances.Release has the same vector.
        long = ai.release("a-long-organisation-name", "azure-linux-self-hosted-deploy-runner")
        self.assertEqual(long, "arc-a-long-organisation-name-azure-linux-sel-3172384b")
        self.assertLessEqual(len(long), 53)

    def test_add_defaults(self):
        bases, inst = ai.plan(args())
        self.assertEqual([b["release"] for b in bases], ["arc-runner-sets-client"])
        self.assertIn("shared.enabled=true", bases[0]["set_typed_values"])
        self.assertEqual([(i["kind"], i["name"]) for i in inst],
                         [("build", "aws-linux-self-hosted-build-runner"), ("deploy", "aws-linux-self-hosted-deploy-runner")])
        # With the build set, the deploy set's pool is the values file's (arc).
        self.assertNotIn("tolerations[0].value", inst[1]["set_values"])
        # The public copy has no build set, and its deploy set goes on the
        # general pool: a from-nothing cluster has no pool for runners.
        _, inst = ai.plan(args(build_available=False))
        self.assertEqual([i["kind"] for i in inst], ["deploy"])
        self.assertIn("instance.sku=general", inst[0]["set_values"])
        self.assertIn("deploy.template.spec.tolerations[0].value=general", inst[0]["set_values"])
        self.assertIn("deploy.listenerTemplate.spec.tolerations[0].value=general", inst[0]["set_values"])

    def test_add_given_instances(self):
        given = [{"kind": "build", "name": "big-builds", "group": "Builders", "labels": "gpu, large",
                  "minRunners": "0", "maxRunners": 4, "sku": "gpu"}]
        _, inst = ai.plan(args(instances=json.dumps(given)))
        self.assertEqual(len(inst), 1)
        i = inst[0]
        self.assertEqual(i["release"], "arc-client-big-builds")
        v = i["set_values"].splitlines()
        self.assertIn("build.runnerScaleSetName=big-builds", v)
        self.assertIn("build.runnerGroup=Builders", v)
        self.assertIn("build.scaleSetLabels[0]=gpu", v)
        self.assertIn("build.scaleSetLabels[1]=large", v)
        self.assertIn("build.template.spec.tolerations[0].value=gpu", v)
        self.assertIn("build.listenerTemplate.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution"
                      ".nodeSelectorTerms[0].matchExpressions[0].values[0]=gpu", v)
        self.assertIn("instance.labels=gpu,large", v)
        t = i["set_typed_values"].splitlines()
        self.assertEqual(t, ["shared.enabled=false", "build.enabled=true", "deploy.enabled=false",
                             "build.minRunners=0", "build.maxRunners=4"])

    def test_refusals(self):
        for bad in ({"kind": "other", "name": "x"}, {"kind": "build", "name": "Upper"},
                    {"kind": "build", "name": "x", "group": "a,b"}, {"kind": "build", "name": "x", "labels": "a=b"},
                    {"kind": "build", "name": "x", "minRunners": 5, "maxRunners": 2},
                    {"kind": "build", "name": "x", "maxRunners": "lots"}, {"kind": "build", "name": "x", "sku": "A B"}):
            with self.assertRaises(ai.Refused, msg=str(bad)):
                ai.plan(args(instances=json.dumps([bad])))
        with self.assertRaises(ai.Refused):
            ai.plan(args(instances=json.dumps([{"kind": "build", "name": "x"}, {"kind": "deploy", "name": "x"}])))
        with self.assertRaises(ai.Refused):
            ai.plan(args(org="bad org"))

    def write_instance(self, root, org, i):
        _, items = ai.plan(args(org=org, instances=json.dumps([i])))
        item = items[0]
        cm = {"apiVersion": "v1", "kind": "ConfigMap",
              "metadata": {"name": f"gom-arc-instance-{item['release']}", "labels": {"gitopsmanager.io/arc-instance": "true"}},
              "data": {k: str(i.get(k, "")) for k in ("org", "kind", "name", "group", "labels", "minRunners", "maxRunners", "sku")}}
        d = os.path.join(root, "infra", "use-dev-eks1", f"arc-{org}", item["release"], "base")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "rendered.yaml"), "w", encoding="utf-8") as f:
            f.write(yaml.safe_dump_all([{"kind": "AutoscalingRunnerSet", "metadata": {"name": i["name"]}}, cm]))
        os.makedirs(os.path.join(root, "infra", "use-dev-eks1", f"arc-{org}", ai.base_release(org), "base"), exist_ok=True)

    def test_all_renders_what_the_repo_has(self):
        with tempfile.TemporaryDirectory() as root:
            self.write_instance(root, "client", {"kind": "deploy", "name": "deployers", "maxRunners": "7"})
            self.write_instance(root, "other", {"kind": "build", "name": "b1", "sku": "build"})
            self.write_instance(root, "other", {"kind": "deploy", "name": "d1"})
            # Not an organisation's folder: skipped.
            os.makedirs(os.path.join(root, "infra", "use-dev-eks1", "arc-system", "arc-controller"))
            bases, inst = ai.plan(args(mode="all", cd_root=root))
            self.assertEqual([b["org"] for b in bases], ["client", "other"])
            # client's deleted default instances stay deleted: only what is there.
            self.assertEqual([(i["org"], i["name"]) for i in inst], [("client", "deployers"), ("other", "b1"), ("other", "d1")])
            self.assertIn("deploy.maxRunners=7", inst[0]["set_typed_values"])
            self.assertIn("build.template.spec.tolerations[0].value=build", inst[1]["set_values"])

    def test_all_first_install_gets_defaults(self):
        with tempfile.TemporaryDirectory() as root:
            bases, inst = ai.plan(args(mode="all", cd_root=root, deploy_name="my-deploy", build_available=False))
            self.assertEqual([b["org"] for b in bases], ["client"])
            self.assertEqual([i["name"] for i in inst], ["my-deploy"])

    def test_azure_push_identity_on_both(self):
        bases, inst = ai.plan(args(cloud="azure", arc_push_client_id="0000-1111"))
        self.assertIn("global.gom.azure.arcPushClientId=0000-1111", bases[0]["set_values"])
        self.assertIn("global.gom.azure.arcPushClientId=0000-1111", inst[0]["set_values"])
        self.assertIn("azure-linux-self-hosted-build-runner", inst[0]["name"])

    def test_env_map_only_without_the_subscription(self):
        # With the subscription the GUI writes the env map: nothing is set.
        bases, _ = ai.plan(args())
        self.assertNotIn("envMap", bases[0]["set_values"] + bases[0]["set_typed_values"])
        # Without it the organisation's release writes this cluster's map.
        bases, inst = ai.plan(args(build_available=False))
        self.assertIn("envMap.create=true", bases[0]["set_typed_values"].splitlines())
        for line in ("envMap.environment=dev", "envMap.dnsZone=dev.example.com",
                     "envMap.containerRegistry=registry.example.com/client"):
            self.assertIn(line, bases[0]["set_values"].splitlines())
        self.assertNotIn("envMap", inst[0]["set_values"] + inst[0]["set_typed_values"])
        # No environment given (an older caller): left alone.
        bases, _ = ai.plan(args(build_available=False, environment=""))
        self.assertNotIn("envMap", bases[0]["set_values"] + bases[0]["set_typed_values"])

    def test_local_cluster_from_the_command_line(self):
        # The install passes --cloud local for k3s: the command must take it.
        import contextlib
        import io
        from unittest import mock
        with tempfile.TemporaryDirectory() as root:
            argv = ["arc_instances.py", "plan", "--cd-root", root, "--cluster", "k3s-local", "--cloud", "local",
                    "--mode", "all", "--org", "client", "--zone-prefix", "k3s",
                    "--environment", "dev", "--dns-zone", "k3s.example.com", "--container-registry", "gom-registry:5000"]
            out = io.StringIO()
            with mock.patch.object(sys, "argv", argv), mock.patch.dict(os.environ, clear=False) as env, \
                    contextlib.redirect_stdout(out):
                env.pop("GITHUB_OUTPUT", None)
                self.assertEqual(ai.main(), 0)
        self.assertIn("arc-runner-sets-client", out.getvalue())
        self.assertIn("deploy local-linux-self-hosted-deploy-runner", out.getvalue())


if __name__ == "__main__":
    unittest.main()
