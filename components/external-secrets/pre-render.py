#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""external-secrets on AKS with platform_identities on: its client ID from the managed
identity Azure Service Operator made (components/platform-identities/client_id.py).
Nothing otherwise."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "platform-identities"))
import client_id  # noqa: E402

client_id.fill("esoClientId", "external-secrets")
