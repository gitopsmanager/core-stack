#!/usr/bin/env python3
# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
"""external-dns on AKS with platform_identities on: its client ID from the managed
identity Azure Service Operator made (components/platform-identities/client_id.py).
Nothing otherwise.

On Google Cloud, also refuse dns_zone_type public. install-core-stack refuses it
already (tools/resolve_stack.py), but this workflow can be called on its own,
and the stack's load balancer is internal: public would write its private
addresses into the public zone, and clients inside the network, which see the
private zone of the same name, would not find them."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "platform-identities"))
import client_id  # noqa: E402

client_id.fill("externalDnsClientId", "external-dns")

# Google Cloud: the private zone only, as resolve_stack.py requires of the stack file.
_set = {}
for _line in os.environ.get("SET_VALUES", "").splitlines():
    _k, _sep, _v = _line.strip().partition("=")
    if _sep:
        _set[_k] = _v.strip()
if _set.get("global.gom.cloud") == "gcp":
    _visibility = _set.get("global.gom.gcp.dnsZoneVisibility") or "private"
    if _visibility != "private":
        print(f"::error::Google Cloud: dns_zone_type must be private; got {_visibility!r}. "
              "external-dns writes the internal load balancer's addresses to the private zone. The public "
              "zone is for Let's Encrypt only: it proves the name there, and nothing else is written to it.")
        sys.exit(1)
