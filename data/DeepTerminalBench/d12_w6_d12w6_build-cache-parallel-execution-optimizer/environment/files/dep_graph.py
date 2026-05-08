"""Dependency Graph - Build dependency resolution.

Currently performs basic topological sort but lacks optimization.
OPTIMIZE THIS: add graph caching, critical path, parallelism levels, reverse deps.
"""


class DependencyGraph:
    """Dependency graph builder and resolver."""

    def __init__(self, targets):
        self.targets = targets
        self._graph = {}  # target -> list of dependencies
        self._build_graph()

    def _build_graph(self):
        """Build adjacency list from target definitions."""
        for name, target in self.targets.items():
            self._graph[name] = target.get("dependencies", [])

    def get_build_order(self):
        """Return topological sort of targets. Basic implementation."""
        visited = set()
        order = []

        def dfs(node):
            if node in visited:
                return
            visited.add(node)
            for dep in self._graph.get(node, []):
                dfs(dep)
            order.append(node)

        for node in sorted(self._graph):
            dfs(node)

        return order

    def analyze(self):
        """Analyze dependency graph. Basic implementation."""
        total_edges = sum(len(deps) for deps in self._graph.values())
        return {
            "total_targets": len(self.targets),
            "total_edges": total_edges,
            "max_depth": 0,
            "critical_path": [],
            "critical_path_length": 0,
            "circular_dependencies": [],
            "parallelism_levels": [],
            "reverse_deps": {}
        }
