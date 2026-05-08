"""Policy evaluation engine — naive implementation.

Evaluates ALL policies for every request in a linear scan.
No indexing, no short-circuit, no pre-compilation of ABAC conditions.
Uses deny-override combining algorithm.
Deep-copies user attributes for each ABAC condition evaluation.
"""
import json
from typing import Dict, List, Any, Optional, Set
from policy_parser import Policy


class PolicyEvaluator:
    """Naive policy evaluator with linear scan and deny-override."""

    def __init__(self, policies: List[Policy], role_resolver=None, users=None):
        self.policies = policies
        self.role_resolver = role_resolver
        self.users = users or {}

    def evaluate(self, request: Dict[str, Any]) -> str:
        """Evaluate all policies against a single request.

        Returns 'ALLOW' or 'DENY'. Uses deny-override combining:
        if ANY applicable policy returns DENY, final decision is DENY.
        """
        user_id = request["user_id"]
        resource_type = request["resource_type"]
        action = request["action"]

        # Deep-copy user data via JSON round-trip (no caching)
        user_data = json.loads(json.dumps(self.users.get(user_id, {})))
        user_roles = user_data.get("roles", [])
        user_attrs = user_data.get("attributes", {})

        # Resolve effective roles (walks hierarchy each time)
        if self.role_resolver:
            effective_roles = self.role_resolver.get_effective_roles(user_roles)
        else:
            effective_roles = set(user_roles)

        has_allow = False
        has_deny = False

        # Linear scan through ALL policies
        for policy in self.policies:
            # Check resource type match
            if policy.resource_type != "*" and policy.resource_type != resource_type:
                continue

            # Check action match
            if policy.action != action:
                continue

            # Check RBAC role match
            if policy.type == "RBAC":
                if policy.role not in effective_roles:
                    continue

            # Check ABAC conditions
            if policy.type == "ABAC" and policy.conditions:
                try:
                    # Build fresh evaluation context each time
                    fresh_attrs = json.loads(json.dumps(user_attrs))
                    ctx = {"user": type("Obj", (), fresh_attrs)()}
                    result = eval(policy.conditions, {"__builtins__": {}}, ctx)
                    if not result:
                        continue
                except Exception:
                    continue

            policy.hit_count += 1

            if policy.effect == "DENY":
                has_deny = True
            elif policy.effect == "ALLOW":
                has_allow = True

        # Deny-override: any DENY means DENY
        if has_deny:
            return "DENY"
        if has_allow:
            return "ALLOW"

        # Default deny (no policy matched)
        return "DENY"

    def evaluate_batch(self, requests: List[Dict[str, Any]]) -> List[str]:
        """Evaluate multiple requests one at a time."""
        return [self.evaluate(req) for req in requests]
