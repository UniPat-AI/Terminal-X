"""
Union-Find (Disjoint Set) data structure with path compression and union-by-rank.
Used for clustering documents based on similarity.
"""


class UnionFind:
    """
    Union-Find with path compression and union-by-rank.
    """

    def __init__(self):
        """Initialize empty Union-Find structure."""
        # TODO: Initialize internal data structures
        pass

    def make_set(self, x):
        """
        Create a new set containing only x.
        If x already exists, do nothing.

        Args:
            x: Element to add
        """
        # TODO: Implement make_set
        pass

    def find(self, x):
        """
        Find the representative of x's set with path compression.
        Every node on the find path points directly to root after this call.

        Args:
            x: Element to find root of
        Returns:
            Root representative of x's set
        """
        # TODO: Implement find with path compression
        pass

    def union(self, x, y):
        """
        Merge sets of x and y using union-by-rank.
        If ranks are equal, x's root becomes the new root and its rank increases.
        Return True if merge happened, False if already in same set.

        Args:
            x: First element
            y: Second element
        Returns:
            True if merged, False if already connected
        """
        # TODO: Implement union with rank
        pass

    def connected(self, x, y):
        """
        Check if x and y are in the same set.

        Args:
            x: First element
            y: Second element
        Returns:
            True if in same set
        """
        # TODO: Implement connected check
        pass

    def get_clusters(self):
        """
        Return dict mapping representative to sorted list of members.
        Each cluster's members sorted alphabetically.

        Returns:
            Dict {representative: [sorted_members]}
        """
        # TODO: Implement cluster extraction
        pass

    def num_clusters(self):
        """Return number of distinct clusters."""
        # TODO: Implement
        pass

    def cluster_sizes(self):
        """Return list of cluster sizes, sorted descending."""
        # TODO: Implement
        pass

    def get_cluster_of(self, x):
        """
        Return sorted list of all members in x's cluster.

        Args:
            x: Element to find cluster of
        Returns:
            Sorted list of cluster members
        """
        # TODO: Implement
        pass
