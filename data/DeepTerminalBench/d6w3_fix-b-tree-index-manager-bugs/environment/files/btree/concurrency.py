"""Read-Write Lock for concurrent access.

BUG-011: acquire_write uses a busy-wait loop instead of
threading.Condition, causing 100% CPU utilization.
"""

import threading


class RWLock:
    """Read-Write lock allowing concurrent readers or exclusive writer."""

    def __init__(self):
        self._lock = threading.Lock()
        self._readers = 0
        self._writer = False
        # BUG-011: Should use Condition variable but doesn't
        # self._condition = threading.Condition(self._lock)

    def acquire_read(self):
        """Acquire read lock."""
        while True:
            with self._lock:
                if not self._writer:
                    self._readers += 1
                    return
            # Spin without yielding (wasteful but works)
            pass

    def release_read(self):
        """Release read lock."""
        with self._lock:
            self._readers -= 1
            # BUG-011: No notification to waiting writers

    def acquire_write(self):
        """Acquire write lock.

        BUG-011: Uses busy-wait loop without yielding.
        When concurrent readers hold the lock, this burns 100% CPU.
        Should use threading.Condition to wait/notify.
        """
        while True:
            with self._lock:
                if self._readers == 0 and not self._writer:
                    self._writer = True
                    return
            # BUG-011: Busy-wait — spins without yielding CPU
            # Should use Condition.wait() instead
            pass

    def release_write(self):
        """Release write lock."""
        with self._lock:
            self._writer = False
            # BUG-011: No notification to waiting readers/writers
