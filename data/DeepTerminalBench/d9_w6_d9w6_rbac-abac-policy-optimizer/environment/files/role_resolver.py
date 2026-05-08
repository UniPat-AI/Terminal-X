"""Role hierarchy resolver — naive implementation.

Walks the hierarchy tree on every request, no caching of effective role sets.
"""
from typing import Dict, Set, List, Any


class RoleResolver:
    """Resolves effective roles by walking the hierarchy tree."""

    def __init__(self, roles_data: Dict[str, Dict[str, Any]]):
        self.roles_data = roles_data

    def get_effective_roles(self, assigned_roles: List[str]) -> Set[str]:
        """Get all effective roles including inherited ones.

        WARNING: This walks the hierarchy tree fresh each time.
        For production use, results should be cached.
        """
        effective = set()
        for role in assigned_roles:
            self._walk_hierarchy(role, effective)
        return effective

    def _walk_hierarchy(self, role: str, visited: Set[str]):
        """Recursively walk up the role hierarchy."""
        if role in visited:
            return
        visited.add(role)
        role_data = self.roles_data.get(role)
        if role_data:
            for parent in role_data.get("parents", []):
                self._walk_hierarchy(parent, visited)
