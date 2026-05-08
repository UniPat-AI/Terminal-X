"""Policy parser for RBAC and ABAC policies."""
import json
from typing import List, Dict, Any, Optional


class Policy:
    """Represents a single access control policy."""
    __slots__ = ['policy_id', 'type', 'role', 'resource_type', 'action',
                 'effect', 'priority', 'conditions', 'hit_count']

    def __init__(self, policy_id: str, policy_type: str, role: Optional[str],
                 resource_type: str, action: str, effect: str, priority: int,
                 conditions: Optional[str] = None):
        self.policy_id = policy_id
        self.type = policy_type
        self.role = role
        self.resource_type = resource_type
        self.action = action
        self.effect = effect
        self.priority = priority
        self.conditions = conditions
        self.hit_count = 0


def load_policies(filepath: str) -> List[Policy]:
    """Load policies from JSON file."""
    with open(filepath) as f:
        data = json.load(f)
    policies = []
    for entry in data:
        p = Policy(
            policy_id=entry["policy_id"],
            policy_type=entry["type"],
            role=entry.get("role"),
            resource_type=entry["resource_type"],
            action=entry["action"],
            effect=entry["effect"],
            priority=entry.get("priority", 50),
            conditions=entry.get("conditions")
        )
        policies.append(p)
    return policies


def load_users(filepath: str) -> Dict[str, Dict[str, Any]]:
    """Load users from JSON file."""
    with open(filepath) as f:
        data = json.load(f)
    users = {}
    for entry in data:
        users[entry["user_id"]] = entry
    return users


def load_roles(filepath: str) -> Dict[str, Dict[str, Any]]:
    """Load role hierarchy from JSON file."""
    with open(filepath) as f:
        data = json.load(f)
    roles = {}
    for entry in data:
        roles[entry["name"]] = entry
    return roles


def load_requests(filepath: str) -> List[Dict[str, Any]]:
    """Load authorization requests from JSONL file."""
    requests = []
    with open(filepath) as f:
        for line in f:
            line = line.strip()
            if line:
                requests.append(json.loads(line))
    return requests
