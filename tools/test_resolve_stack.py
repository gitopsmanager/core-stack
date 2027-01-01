#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""resolve_stack.py: on AWS, a stack file with no secrets_role_arn is accepted
only when External Secrets' own role can read the secrets."""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def example():
    with open(os.path.join(ROOT, "stacks", "example-aws.json"), encoding="utf-8") as f:
        stack = json.load(f)
    stack["cluster"] = "demo"
    return stack


def resolve(stack):
    env = {k: v for k, v in os.environ.items() if k != "GITHUB_ACTIONS"}
    env.pop("GITHUB_OUTPUT", None)
    with tempfile.TemporaryDirectory() as tmp:
        with open(os.path.join(tmp, "demo.json"), "w", encoding="utf-8") as f:
            json.dump(stack, f)
        return subprocess.run([sys.executable, os.path.join(HERE, "resolve_stack.py"), "--cluster", "demo",
                               "--stacks-dir", tmp, "--repo", "example/core-stack", "--ref", "v0"],
                              capture_output=True, text=True, env=env)


class SecretsRole(unittest.TestCase):
    def test_the_example_with_the_role_resolves(self):
        r = resolve(example())
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_no_role_and_a_role_made_at_the_create_is_refused(self):
        stack = example()
        del stack["secrets_role_arn"]
        r = resolve(stack)
        self.assertEqual(r.returncode, 1)
        self.assertIn("secrets_role_arn is missing", r.stderr)
        self.assertIn("platform_identities is true", r.stderr)

    def test_an_empty_role_is_no_role(self):
        stack = example()
        stack["secrets_role_arn"] = ""
        self.assertEqual(resolve(stack).returncode, 1)

    def test_no_role_with_platform_identities_resolves(self):
        stack = example()
        del stack["secrets_role_arn"]
        stack["platform_identities"] = True
        r = resolve(stack)
        self.assertEqual(r.returncode, 0, r.stderr)


if __name__ == "__main__":
    unittest.main()
