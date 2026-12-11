#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Local tests for layout.py, and for render.sh's CD repo folder end to end on
a small fixture chart (skipped without helm, bash and kustomize or kubectl).

    python3 .github/actions/render-component/test_layout.py

Needs PyYAML. Writes only under a temporary directory.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import layout  # noqa: E402


def args(**kw):
    d = dict(cloud="aws", environment="dev", cluster="c1", component="comp", release="comp")
    d.update(kw)
    return types.SimpleNamespace(**d)


class LayersTest(unittest.TestCase):
    def test_values_order_ours_then_theirs(self):
        self.assertEqual(layout.layers(args(), "values"),
                         ["values.yaml", "values-subscription.yaml", "values-aws.yaml",
                          "values.dev.yaml", "values.c1.yaml"])

    def test_release_layer_only_when_release_differs(self):
        self.assertEqual(layout.layers(args(component="arc-runner-sets", release="arc-runner-sets-client"),
                                       "values")[-1], "values.arc-runner-sets-client.yaml")
        self.assertNotIn("values.comp.yaml", layout.layers(args(), "values"))

    def test_patch_order(self):
        self.assertEqual(layout.layers(args(cloud="gcp"), "patch"),
                         ["patch.yaml", "patch-gcp.yaml", "patch.dev.yaml", "patch.c1.yaml"])

    def test_same_environment_and_cluster_name_once(self):
        names = layout.layers(args(environment="x", cluster="x"), "values")
        self.assertEqual(names.count("values.x.yaml"), 1)


class PatchEntriesTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def entries(self, text):
        p = os.path.join(self.dir, "patch.dev.yaml")
        with open(p, "w", encoding="utf-8") as f:
            f.write(textwrap.dedent(text))
        return layout.patch_entries(p)

    def test_strategic_merge_documents(self):
        e = self.entries("""\
            apiVersion: apps/v1
            kind: Deployment
            metadata: {name: a, namespace: ns}
            spec: {replicas: 2}
            ---
            apiVersion: v1
            kind: Service
            metadata: {name: b}
            """)
        self.assertEqual(len(e), 2)
        self.assertIn("kind: Deployment", e[0]["patch"])

    def test_entry_list(self):
        e = self.entries("""\
            - target: {kind: Deployment, name: a}
              patch: |-
                - op: add
                  path: /metadata/labels/x
                  value: y
            """)
        self.assertEqual(e[0]["target"]["kind"], "Deployment")

    def test_file_path_refused(self):
        with self.assertRaises(SystemExit):
            self.entries("- path: other.yaml\n")

    def test_object_without_name_refused(self):
        with self.assertRaises(SystemExit):
            self.entries("apiVersion: v1\nkind: Service\nmetadata: {}\n")


CHART = {
    "Chart.yaml": "apiVersion: v2\nname: fixture\nversion: 0.1.0\n",
    "values.yaml": "replicas: 1\nlabel: ours\n",
    "values-aws.yaml": "label: ours-aws\n",
    "templates/deploy.yaml": textwrap.dedent("""\
        apiVersion: apps/v1
        kind: Deployment
        metadata:
          name: app
          namespace: {{ .Release.Namespace }}
          labels: {who: {{ .Values.label | quote }}}
        spec:
          replicas: {{ .Values.replicas }}
          selector: {matchLabels: {app: app}}
          template:
            metadata: {labels: {app: app}}
            spec: {containers: [{name: app, image: "example/app:1"}]}
        """),
    "crds/widgets.yaml": textwrap.dedent("""\
        apiVersion: apiextensions.k8s.io/v1
        kind: CustomResourceDefinition
        metadata:
          name: widgets.example.com
        spec:
          group: example.com
          scope: Namespaced
          names: {kind: Widget, plural: widgets, singular: widget}
          versions:
            - name: v1
              served: true
              storage: true
              schema: {openAPIV3Schema: {type: object, x-kubernetes-preserve-unknown-fields: true}}
        """),
}


@unittest.skipUnless(shutil.which("helm") and shutil.which("bash")
                     and (shutil.which("kustomize") or shutil.which("kubectl")),
                     "helm, bash and kustomize or kubectl needed")
class RenderFolderTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.chart = os.path.join(self.dir, "chart")
        self.out = os.path.join(self.dir, "cd", "infra", "c1", "ns", "fixture")
        for path, body in CHART.items():
            self.put(path, body)

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def put(self, path, body):
        p = os.path.join(self.chart, path)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w", encoding="utf-8", newline="\n") as f:
            f.write(body)

    def render(self, **extra):
        fwd = lambda p: p.replace(os.sep, "/")
        env = dict(os.environ, CHART_DIR=fwd(self.chart), COMPONENT="fixture", RELEASE="fixture", NAMESPACE="ns",
                   CLOUD="aws", ENVIRONMENT="dev", CLUSTER="c1", OUTPUT_DIR=fwd(self.out),
                   APP_PATH="infra/c1/ns/fixture/overlays/dev", CORE_STACK_REF="v2027.02.0",
                   RUNNER_TEMP=fwd(self.dir), GITHUB_OUTPUT=fwd(os.path.join(self.dir, "gh-output")))
        env.update(extra)
        return subprocess.run([shutil.which("bash"), "render.sh"], cwd=HERE, env=env, capture_output=True, text=True)

    def built(self):
        cmd = ["kustomize", "build"] if shutil.which("kustomize") else ["kubectl", "kustomize"]
        r = subprocess.run(cmd + [os.path.join(self.out, "overlays", "dev")], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def read(self, *path):
        with open(os.path.join(self.out, *path), encoding="utf-8") as f:
            return f.read()

    def test_folder_layout_and_client_layers(self):
        self.put("values.dev.yaml", "replicas: 2\n")
        self.put("values.c1.yaml", "replicas: 3\n")
        self.put("values.prod.yaml", "replicas: 9\n")  # another environment's: not used
        r = self.render()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(sorted(os.listdir(os.path.join(self.out, "values"))),
                         ["values-aws.yaml", "values.c1.yaml", "values.dev.yaml", "values.yaml"])
        out = self.built()
        self.assertIn("replicas: 3", out)
        self.assertIn("who: ours-aws", out)
        rec = json.loads(self.read("create.json"))
        self.assertEqual(rec["applications"][0]["path"], "infra/c1/ns/fixture/overlays/dev")
        self.assertEqual(rec["coreStack"]["values"],
                         ["values.yaml", "values-aws.yaml", "values.dev.yaml", "values.c1.yaml"])
        self.assertEqual(rec["coreStack"]["ref"], "v2027.02.0")

    def test_crds_kept_out_of_what_argo_cd_syncs(self):
        r = self.render()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("widgets.example.com", self.read("base", "crds.yaml"))
        self.assertNotIn("CustomResourceDefinition", self.read("base", "rendered.yaml"))
        self.assertNotIn("CustomResourceDefinition", self.built())
        self.assertEqual(json.loads(self.read("create.json"))["coreStack"]["crds"], ["widgets.example.com"])
        with open(os.path.join(self.dir, "gh-output"), encoding="utf-8") as f:
            self.assertIn("crds_file=", f.read())

    def test_patches_applied_in_order(self):
        self.put("patches/patch.dev.yaml", textwrap.dedent("""\
            apiVersion: apps/v1
            kind: Deployment
            metadata: {name: app, namespace: ns, labels: {who: dev}}
            """))
        self.put("patches/patch.c1.yaml", textwrap.dedent("""\
            - target: {kind: Deployment, name: app}
              patch: |-
                - op: replace
                  path: /metadata/labels/who
                  value: c1
            """))
        r = self.render()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("who: c1", self.built())
        self.assertEqual(sorted(os.listdir(os.path.join(self.out, "patches"))), ["patch.c1.yaml", "patch.dev.yaml"])

    def test_patch_that_matches_nothing_fails(self):
        self.put("patches/patch.dev.yaml", "apiVersion: apps/v1\nkind: Deployment\nmetadata: {name: nope, namespace: ns}\n")
        r = self.render()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("overlay does not build", r.stdout)

    def test_stale_files_do_not_survive(self):
        self.put("values.dev.yaml", "replicas: 2\n")
        self.assertEqual(self.render().returncode, 0)
        os.remove(os.path.join(self.chart, "values.dev.yaml"))
        self.assertEqual(self.render().returncode, 0)
        self.assertFalse(os.path.exists(os.path.join(self.out, "values", "values.dev.yaml")))

    def test_pre_render_can_change_the_staged_copy(self):
        script = os.path.join(self.dir, "pre.py")
        with open(script, "w", encoding="utf-8") as f:
            f.write("import os\nopen(os.path.join(os.environ['VALUES_DIR'], 'values.c1.yaml'), 'w').write('replicas: 5\\n')\n")
        r = self.render(PRE_RENDER=script.replace(os.sep, "/"))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("replicas: 5", self.built())
        self.assertFalse(os.path.exists(os.path.join(self.chart, "values.c1.yaml")))

    def test_client_files_from_the_client_checkout(self):
        # Theirs from the client's folder (their main branch); ours, and a
        # stray copy of theirs in the tag's folder, are not taken from there.
        self.put("values.c1.yaml", "replicas: 9\n")
        client = os.path.join(self.dir, "client")
        os.makedirs(os.path.join(client, "patches"))
        with open(os.path.join(client, "values.c1.yaml"), "w", encoding="utf-8") as f:
            f.write("replicas: 4\n")
        with open(os.path.join(client, "values.yaml"), "w", encoding="utf-8") as f:
            f.write("label: not-ours\n")
        with open(os.path.join(client, "patches", "patch.dev.yaml"), "w", encoding="utf-8") as f:
            f.write("apiVersion: apps/v1\nkind: Deployment\nmetadata: {name: app, namespace: ns, labels: {who: client}}\n")
        r = self.render(CLIENT_DIR=client.replace(os.sep, "/"))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        out = self.built()
        self.assertIn("replicas: 4", out)
        self.assertIn("who: client", out)
        self.assertNotIn("not-ours", out)

    def test_gcp_accepted(self):
        self.assertEqual(self.render(CLOUD="gcp").returncode, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
