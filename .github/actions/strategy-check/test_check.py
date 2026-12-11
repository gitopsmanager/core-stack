# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""python3 -m unittest discover -s .github/actions/strategy-check"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check  # noqa: E402


def workload(kind, strategy=None, api="apps/v1"):
    spec = {}
    if strategy is not None:
        spec[check.KINDS.get(kind, ("updateStrategy",))[0]] = strategy
    return {"apiVersion": api, "kind": kind, "metadata": {"name": "x"}, "spec": spec}


class Wanted(unittest.TestCase):
    def test_deployment_to_recreate(self):
        self.assertEqual(check.wanted(workload("Deployment", {"type": "Recreate"})), ("strategy", "Recreate"))

    def test_statefulset_to_ondelete(self):
        self.assertEqual(check.wanted(workload("StatefulSet", {"type": "OnDelete"})), ("updateStrategy", "OnDelete"))

    def test_no_strategy_or_rolling_update_is_left(self):
        self.assertIsNone(check.wanted(workload("Deployment")))
        self.assertIsNone(check.wanted(workload("Deployment", {"type": "RollingUpdate"})))
        self.assertIsNone(check.wanted(workload("StatefulSet", {"type": "RollingUpdate"})))

    def test_daemonset_is_left(self):
        # OnDelete may keep rollingUpdate on a DaemonSet: the API accepts it.
        self.assertIsNone(check.wanted(workload("DaemonSet", {"type": "OnDelete"})))

    def test_a_render_that_names_rolling_update_itself_is_left(self):
        # Invalid as rendered: the sync says so; this does not hide it.
        self.assertIsNone(check.wanted(workload("Deployment", {"type": "Recreate", "rollingUpdate": {}})))

    def test_another_api_group_is_left(self):
        self.assertIsNone(check.wanted(workload("Deployment", {"type": "Recreate"}, api="example.io/v1")))


class InTheWay(unittest.TestCase):
    def test_defaults_are_in_the_way(self):
        live = workload("Deployment", {"type": "RollingUpdate", "rollingUpdate": {"maxSurge": "25%"}})
        self.assertTrue(check.in_the_way(live, "strategy"))

    def test_already_changed_is_not(self):
        self.assertFalse(check.in_the_way(workload("Deployment", {"type": "Recreate"}), "strategy"))
        self.assertFalse(check.in_the_way(workload("Deployment"), "strategy"))


if __name__ == "__main__":
    unittest.main()
