#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""Local tests for filter.py, and for render.sh end to end on a small
fixture chart (skipped when helm or bash is not on the PATH).

    python3 .github/actions/render-component/test_filter.py

Needs PyYAML. Writes only under a temporary directory; render.sh keeps its
Helm state under RUNNER_TEMP, which is that directory here.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import filter as flt  # noqa: E402

EMPTY_SECRET = """\
# Source: op/templates/webhook.yaml
apiVersion: v1
kind: Secret
metadata:
  name: elastic-webhook-server-cert
  namespace: elastic-system
  labels:
    app: x
type: kubernetes.io/tls
"""
DATA_SECRET = """\
apiVersion: v1
kind: Secret
metadata:
  name: leaky
  namespace: default
data:
  password: aHVudGVyMg==
"""
STRINGDATA_SECRET = """\
apiVersion: v1
kind: Secret
metadata:
  name: leaky2
stringData:
  password: hunter2
"""
CONFIGMAP = """\
# Source: op/templates/cm.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: cm
data:
  # A value that looks like a separator and a Secret, inside a block scalar.
  note: |
    ---
    kind: Secret
    data: {}
"""


def render(*docs):
    return "".join("---\n" + d for d in docs)


class FilterTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def run_filter(self, text, drop=None):
        src = os.path.join(self.dir, "in.yaml")
        dst = os.path.join(self.dir, "out.yaml")
        if os.path.exists(dst):
            os.remove(dst)
        with open(src, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        drop_path = None
        if drop is not None:
            drop_path = os.path.join(self.dir, "render-drop.yaml")
            with open(drop_path, "w", encoding="utf-8") as f:
                f.write(drop)
        errors = flt.run(src, dst, drop_path)
        out = None
        if os.path.exists(dst):
            with open(dst, encoding="utf-8") as f:
                out = f.read()
        return errors, out

    def test_empty_secret_allowed_and_bytes_kept(self):
        text = render(CONFIGMAP, EMPTY_SECRET)
        errors, out = self.run_filter(text)
        self.assertEqual(errors, [])
        self.assertEqual(out, text)

    def test_empty_data_map_allowed(self):
        errors, _ = self.run_filter(render(EMPTY_SECRET + "data: {}\n"))
        self.assertEqual(errors, [])

    def test_secret_with_data_fails(self):
        errors, out = self.run_filter(render(CONFIGMAP, DATA_SECRET))
        self.assertEqual(len(errors), 1)
        self.assertIn("Secret/default/leaky", errors[0])
        self.assertIn("password", errors[0])
        self.assertIsNone(out, "nothing is written on failure")

    def test_secret_with_stringdata_fails(self):
        errors, _ = self.run_filter(render(STRINGDATA_SECRET))
        self.assertEqual(len(errors), 1)
        self.assertIn("leaky2", errors[0])

    def test_secret_inside_a_list_fails(self):
        lst = ("apiVersion: v1\nkind: List\nitems:\n"
               "  - apiVersion: v1\n    kind: Secret\n    metadata:\n      name: in-a-list\n"
               "    data:\n      k: dg==\n")
        errors, _ = self.run_filter(render(lst))
        self.assertEqual(len(errors), 1)

    def test_separator_in_block_scalar_is_not_a_document(self):
        errors, out = self.run_filter(render(CONFIGMAP))
        self.assertEqual(errors, [])
        self.assertIn("kind: Secret", out)

    def test_drop_removes_the_listed_object_only(self):
        drop = "drop:\n  - kind: Secret\n    name: leaky\n    namespace: default\n"
        errors, out = self.run_filter(render(CONFIGMAP, DATA_SECRET, EMPTY_SECRET), drop)
        self.assertEqual(errors, [])
        self.assertNotIn("aHVudGVyMg==", out)
        self.assertIn("name: cm", out)
        self.assertIn("elastic-webhook-server-cert", out)

    def test_drop_entry_that_matches_nothing_fails(self):
        drop = "drop:\n  - kind: Secret\n    name: renamed-upstream\n"
        errors, out = self.run_filter(render(CONFIGMAP), drop)
        self.assertEqual(len(errors), 1)
        self.assertIn("matched nothing", errors[0])
        self.assertIsNone(out)

    def test_drop_namespace_must_match(self):
        drop = "drop:\n  - kind: Secret\n    name: leaky\n    namespace: other\n"
        errors, _ = self.run_filter(render(DATA_SECRET), drop)
        self.assertEqual(len(errors), 2)  # unmatched entry, and the Secret is still there

    def test_bad_yaml_fails(self):
        errors, _ = self.run_filter("---\nkind: [unclosed\n")
        self.assertTrue(errors and "could not parse" in errors[0])


CHART = {
    "Chart.yaml": "apiVersion: v2\nname: fixture\nversion: 0.1.0\n",
    "values.yaml": "global:\n  gom:\n    caBundle: \"\"\nwithData: false\n",
    "templates/empty-secret.yaml": textwrap.dedent("""\
        apiVersion: v1
        kind: Secret
        metadata:
          name: operator-fills-this
          namespace: {{ .Release.Namespace }}
        type: Opaque
        """),
    "templates/cm.yaml": textwrap.dedent("""\
        apiVersion: v1
        kind: ConfigMap
        metadata:
          name: ca
        data:
          caBundle: {{ .Values.global.gom.caBundle | quote }}
        """),
    "templates/data-secret.yaml": textwrap.dedent("""\
        {{- if .Values.withData }}
        apiVersion: v1
        kind: Secret
        metadata:
          name: generated-key
          namespace: {{ .Release.Namespace }}
        data:
          tls.key: {{ "not-a-key" | b64enc }}
        {{- end }}
        """),
}


@unittest.skipUnless(shutil.which("helm") and shutil.which("bash"), "helm and bash needed")
class RenderShTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.chart = os.path.join(self.dir, "chart")
        for path, body in CHART.items():
            p = os.path.join(self.chart, path)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w", encoding="utf-8", newline="\n") as f:
                f.write(body)

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def render(self, **extra):
        # Forward slashes: Git Bash on Windows reads C:/x, not C:\x.
        fwd = lambda p: p.replace(os.sep, "/")
        out = os.path.join(self.dir, "out")
        env = dict(os.environ, CHART_DIR=fwd(self.chart), COMPONENT="fixture", RELEASE="fixture", NAMESPACE="ns", CLOUD="aws",
                   ENVIRONMENT="dev", CLUSTER="c1", OUTPUT_DIR=fwd(out), RUNNER_TEMP=fwd(self.dir),
                   GITHUB_OUTPUT=fwd(os.path.join(self.dir, "gh-output")), **extra)
        # The PATH's bash: on Windows a bare "bash" finds System32's WSL first.
        r = subprocess.run([shutil.which("bash"), "render.sh"], cwd=HERE, env=env,
                           capture_output=True, text=True)
        rendered = os.path.join(out, "base", "rendered.yaml")
        body = None
        if os.path.exists(rendered):
            with open(rendered, encoding="utf-8") as f:
                body = f.read()
        return r, body

    def test_empty_secret_renders(self):
        r, body = self.render()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("operator-fills-this", body)

    def test_secret_with_data_fails(self):
        r, body = self.render(SET_TYPED_VALUES="withData=true")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("generated-key", r.stdout)
        self.assertIsNone(body)

    def test_dropped_secret_with_data_passes(self):
        with open(os.path.join(self.chart, "render-drop.yaml"), "w", encoding="utf-8") as f:
            f.write("drop:\n  - kind: Secret\n    name: generated-key\n")
        r, body = self.render(SET_TYPED_VALUES="withData=true")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("generated-key", body)

    def test_base64_values(self):
        pem = "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n"
        import base64
        import json
        r, body = self.render(SET_BASE64_VALUES=json.dumps({"global.gom.caBundle": pem}))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn(base64.b64encode(pem.encode()).decode(), body)

    def test_base64_values_not_json_fails(self):
        r, _ = self.render(SET_BASE64_VALUES="not json")
        self.assertNotEqual(r.returncode, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
