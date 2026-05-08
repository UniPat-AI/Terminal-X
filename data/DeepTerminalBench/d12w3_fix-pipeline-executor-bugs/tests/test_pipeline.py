"""
Unit tests for the Pipeline Executor.
Tests each bug fix and core feature with targeted test cases.
"""

import sys
import os
import tempfile
import time
import unittest
import yaml

sys.path.insert(0, '/app/repo')

from pipeline import PipelineExecutor, CycleError, run_pipeline


class TestCycleDetection(unittest.TestCase):
    """Cycle detection must raise CycleError."""

    def _cfg(self, tasks, env=None):
        config = {'tasks': tasks}
        if env:
            config['env'] = env
        f = tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False)
        yaml.dump(config, f)
        f.close()
        return f.name

    def test_simple_cycle(self):
        path = self._cfg([
            {'name': 'A', 'command': 'true', 'depends_on': ['B']},
            {'name': 'B', 'command': 'true', 'depends_on': ['A']},
        ])
        with self.assertRaises(CycleError) as ctx:
            run_pipeline(path)
        self.assertIn('cycle', str(ctx.exception).lower())
        os.unlink(path)

    def test_three_node_cycle(self):
        path = self._cfg([
            {'name': 'A', 'command': 'true', 'depends_on': ['C']},
            {'name': 'B', 'command': 'true', 'depends_on': ['A']},
            {'name': 'C', 'command': 'true', 'depends_on': ['B']},
        ])
        with self.assertRaises(CycleError):
            run_pipeline(path)
        os.unlink(path)

    def test_self_cycle(self):
        path = self._cfg([
            {'name': 'A', 'command': 'true', 'depends_on': ['A']},
        ])
        with self.assertRaises(CycleError):
            run_pipeline(path)
        os.unlink(path)

    def test_no_cycle(self):
        path = self._cfg([
            {'name': 'A', 'command': 'true'},
            {'name': 'B', 'command': 'true', 'depends_on': ['A']},
            {'name': 'C', 'command': 'true', 'depends_on': ['B']},
        ])
        results = run_pipeline(path)
        self.assertEqual(len(results), 3)
        for r in results:
            self.assertEqual(r['status'], 'success')
        os.unlink(path)


class TestRetryLogic(unittest.TestCase):
    """Test retry semantics: retries=N means N+1 total attempts."""

    def _cfg(self, tasks, env=None):
        config = {'tasks': tasks}
        if env:
            config['env'] = env
        f = tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False)
        yaml.dump(config, f)
        f.close()
        return f.name

    def test_zero_retries_executes_once(self):
        path = self._cfg([
            {'name': 'A', 'command': 'true', 'retries': 0},
        ])
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'success')
        self.assertEqual(results[0]['attempts'], 1)
        os.unlink(path)

    def test_zero_retries_fails_once(self):
        path = self._cfg([
            {'name': 'A', 'command': 'false', 'retries': 0},
        ])
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'failed')
        self.assertEqual(results[0]['attempts'], 1)
        os.unlink(path)

    def test_two_retries_three_attempts(self):
        path = self._cfg([
            {'name': 'A', 'command': 'false', 'retries': 2},
        ])
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'failed')
        self.assertEqual(results[0]['attempts'], 3)
        os.unlink(path)

    def test_default_retries(self):
        path = self._cfg([
            {'name': 'A', 'command': 'true'},
        ])
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'success')
        self.assertEqual(results[0]['attempts'], 1)
        os.unlink(path)


class TestErrorPropagation(unittest.TestCase):
    """Failed tasks must propagate failure to downstream dependents."""

    def _cfg(self, tasks, env=None):
        config = {'tasks': tasks}
        if env:
            config['env'] = env
        f = tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False)
        yaml.dump(config, f)
        f.close()
        return f.name

    def test_direct_dependent_skipped(self):
        path = self._cfg([
            {'name': 'A', 'command': 'false'},
            {'name': 'B', 'command': 'true', 'depends_on': ['A']},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'skipped')
        os.unlink(path)

    def test_transitive_propagation(self):
        path = self._cfg([
            {'name': 'A', 'command': 'false'},
            {'name': 'B', 'command': 'true', 'depends_on': ['A']},
            {'name': 'C', 'command': 'true', 'depends_on': ['B']},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'skipped')
        self.assertEqual(rm['C']['status'], 'skipped')
        os.unlink(path)

    def test_independent_unaffected(self):
        path = self._cfg([
            {'name': 'A', 'command': 'false'},
            {'name': 'B', 'command': 'true', 'depends_on': ['A']},
            {'name': 'C', 'command': 'true'},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'skipped')
        self.assertEqual(rm['C']['status'], 'success')
        os.unlink(path)


class TestAllowFailure(unittest.TestCase):
    """Tests for the allow_failure feature."""

    def _cfg(self, tasks, env=None):
        config = {'tasks': tasks}
        if env:
            config['env'] = env
        f = tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False)
        yaml.dump(config, f)
        f.close()
        return f.name

    def test_allow_failure_dep_does_not_block_downstream(self):
        """If a dependency has allow_failure=True and fails, downstream should still run."""
        path = self._cfg([
            {'name': 'lint', 'command': 'false', 'allow_failure': True},
            {'name': 'test', 'command': 'true', 'depends_on': ['lint']},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['lint']['status'], 'failed')
        self.assertEqual(rm['test']['status'], 'success')
        os.unlink(path)

    def test_allow_failure_does_not_skip_transitive(self):
        """allow_failure task failing should NOT skip transitive dependents."""
        path = self._cfg([
            {'name': 'A', 'command': 'false', 'allow_failure': True},
            {'name': 'B', 'command': 'true', 'depends_on': ['A']},
            {'name': 'C', 'command': 'true', 'depends_on': ['B']},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'success')
        self.assertEqual(rm['C']['status'], 'success')
        os.unlink(path)

    def test_allow_failure_reports_failed_status(self):
        """allow_failure task still reports as 'failed', not 'success'."""
        path = self._cfg([
            {'name': 'A', 'command': 'false', 'allow_failure': True},
        ])
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'failed')
        self.assertEqual(results[0]['attempts'], 1)
        os.unlink(path)

    def test_non_allow_failure_dep_blocks_even_if_current_allows(self):
        """If a dep does NOT have allow_failure but current task does, dep failure still blocks."""
        path = self._cfg([
            {'name': 'A', 'command': 'false'},
            {'name': 'B', 'command': 'true', 'depends_on': ['A'], 'allow_failure': True},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'skipped')
        os.unlink(path)

    def test_allow_failure_no_group_cancellation(self):
        """allow_failure task failing should NOT cancel group members."""
        path = self._cfg([
            {'name': 'A', 'command': 'false', 'allow_failure': True, 'group': 'g', 'priority': 1},
            {'name': 'B', 'command': 'true', 'group': 'g', 'priority': 2},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'success')
        os.unlink(path)

    def test_non_allow_failure_group_still_cancels(self):
        """Non-allow_failure task failing SHOULD cancel group members."""
        path = self._cfg([
            {'name': 'A', 'command': 'false', 'group': 'g', 'priority': 1},
            {'name': 'B', 'command': 'true', 'group': 'g', 'priority': 2},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'cancelled')
        os.unlink(path)

    def test_allow_failure_then_real_failure_group_cancels(self):
        """allow_failure fails first, then real failure should still cancel remaining."""
        path = self._cfg([
            {'name': 'soft', 'command': 'false', 'allow_failure': True, 'group': 'g', 'priority': 1},
            {'name': 'hard', 'command': 'false', 'group': 'g', 'priority': 2},
            {'name': 'last', 'command': 'true', 'group': 'g', 'priority': 3},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['soft']['status'], 'failed')
        self.assertEqual(rm['hard']['status'], 'failed')
        self.assertEqual(rm['last']['status'], 'cancelled')
        os.unlink(path)

    def test_allow_failure_does_not_poison_group_for_later_failures(self):
        """An allow_failure failure must not prevent later non-allow_failure failures from cancelling the group.

        Scenario: check (allow_failure) fails, build succeeds, push (no allow_failure) fails.
        Push's failure should cancel remaining group member 'notify'.
        The group tracking must not be "used up" by the earlier allow_failure failure.
        """
        path = self._cfg([
            {'name': 'check', 'command': 'false', 'allow_failure': True, 'group': 'deploy', 'priority': 1},
            {'name': 'build', 'command': 'true', 'group': 'deploy', 'priority': 2},
            {'name': 'push', 'command': 'false', 'group': 'deploy', 'priority': 3},
            {'name': 'notify', 'command': 'true', 'group': 'deploy', 'priority': 4},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['check']['status'], 'failed')
        self.assertEqual(rm['build']['status'], 'success')
        self.assertEqual(rm['push']['status'], 'failed')
        self.assertEqual(rm['notify']['status'], 'cancelled')
        os.unlink(path)

    def test_mixed_deps_allow_and_normal(self):
        """Task depends on both an allow_failure (fails) and normal (succeeds) dep."""
        path = self._cfg([
            {'name': 'lint', 'command': 'false', 'allow_failure': True},
            {'name': 'build', 'command': 'true'},
            {'name': 'test', 'command': 'true', 'depends_on': ['lint', 'build']},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['lint']['status'], 'failed')
        self.assertEqual(rm['build']['status'], 'success')
        self.assertEqual(rm['test']['status'], 'success')
        os.unlink(path)


class TestEnvironmentVariables(unittest.TestCase):
    """Tests for environment variable propagation."""

    def _cfg(self, tasks, env=None):
        config = {'tasks': tasks}
        if env:
            config['env'] = env
        f = tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False)
        yaml.dump(config, f)
        f.close()
        return f.name

    def test_task_env_overrides_global_env(self):
        """Task-specific env should override global env for same key."""
        outfile = tempfile.mktemp()
        path = self._cfg(
            [{'name': 'A', 'command': f'echo $MY_VAR > {outfile}',
              'env': {'MY_VAR': 'task_value'}}],
            env={'MY_VAR': 'global_value'}
        )
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'success')
        with open(outfile) as f:
            val = f.read().strip()
        self.assertEqual(val, 'task_value')
        os.unlink(path)
        os.unlink(outfile)

    def test_global_env_available(self):
        """Global env vars should be available to tasks."""
        outfile = tempfile.mktemp()
        path = self._cfg(
            [{'name': 'A', 'command': f'echo $PIPELINE_ID > {outfile}'}],
            env={'PIPELINE_ID': 'run_42'}
        )
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'success')
        with open(outfile) as f:
            val = f.read().strip()
        self.assertEqual(val, 'run_42')
        os.unlink(path)
        os.unlink(outfile)

    def test_task_env_without_global(self):
        """Task env works even without global env."""
        outfile = tempfile.mktemp()
        path = self._cfg(
            [{'name': 'A', 'command': f'echo $TASK_KEY > {outfile}',
              'env': {'TASK_KEY': 'hello'}}]
        )
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'success')
        with open(outfile) as f:
            val = f.read().strip()
        self.assertEqual(val, 'hello')
        os.unlink(path)
        os.unlink(outfile)


class TestGroupCancellation(unittest.TestCase):
    """Test group failure cancellation semantics."""

    def _cfg(self, tasks, env=None):
        config = {'tasks': tasks}
        if env:
            config['env'] = env
        f = tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False)
        yaml.dump(config, f)
        f.close()
        return f.name

    def test_group_failure_cancels_unexecuted(self):
        path = self._cfg([
            {'name': 'A', 'command': 'false', 'group': 'build', 'priority': 1},
            {'name': 'B', 'command': 'true', 'group': 'build', 'priority': 2},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'cancelled')
        self.assertEqual(rm['B']['attempts'], 0)
        self.assertEqual(rm['B']['duration'], 0.0)
        os.unlink(path)

    def test_completed_group_member_keeps_status(self):
        path = self._cfg([
            {'name': 'A', 'command': 'true', 'group': 'test', 'priority': 1},
            {'name': 'B', 'command': 'false', 'group': 'test', 'priority': 2},
            {'name': 'C', 'command': 'true', 'group': 'test', 'priority': 3},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'success')
        self.assertEqual(rm['B']['status'], 'failed')
        self.assertEqual(rm['C']['status'], 'cancelled')
        os.unlink(path)

    def test_different_groups_independent(self):
        path = self._cfg([
            {'name': 'A', 'command': 'false', 'group': 'g1', 'priority': 1},
            {'name': 'B', 'command': 'true', 'group': 'g1', 'priority': 2},
            {'name': 'C', 'command': 'true', 'group': 'g2', 'priority': 3},
        ])
        results = run_pipeline(path)
        rm = {r['name']: r for r in results}
        self.assertEqual(rm['A']['status'], 'failed')
        self.assertEqual(rm['B']['status'], 'cancelled')
        self.assertEqual(rm['C']['status'], 'success')
        os.unlink(path)


class TestPriorityOrdering(unittest.TestCase):
    """Tasks should be ordered by (priority, name) within dependency constraints."""

    def _cfg(self, tasks, env=None):
        config = {'tasks': tasks}
        if env:
            config['env'] = env
        f = tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False)
        yaml.dump(config, f)
        f.close()
        return f.name

    def test_priority_ordering(self):
        path = self._cfg([
            {'name': 'low', 'command': 'true', 'priority': 50},
            {'name': 'high', 'command': 'true', 'priority': 10},
            {'name': 'med', 'command': 'true', 'priority': 30},
        ])
        results = run_pipeline(path)
        names = [r['name'] for r in results]
        self.assertEqual(names, ['high', 'med', 'low'])
        os.unlink(path)

    def test_same_priority_alphabetical(self):
        path = self._cfg([
            {'name': 'charlie', 'command': 'true', 'priority': 10},
            {'name': 'alpha', 'command': 'true', 'priority': 10},
            {'name': 'bravo', 'command': 'true', 'priority': 10},
        ])
        results = run_pipeline(path)
        names = [r['name'] for r in results]
        self.assertEqual(names, ['alpha', 'bravo', 'charlie'])
        os.unlink(path)


class TestTimeout(unittest.TestCase):
    """Timeout is per-attempt, in seconds."""

    def _cfg(self, tasks, env=None):
        config = {'tasks': tasks}
        if env:
            config['env'] = env
        f = tempfile.NamedTemporaryFile(mode='w', suffix='.yaml', delete=False)
        yaml.dump(config, f)
        f.close()
        return f.name

    def test_timeout_kills_long_task(self):
        path = self._cfg([
            {'name': 'slow', 'command': 'sleep 10', 'timeout': 1},
        ])
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'failed')
        os.unlink(path)

    def test_fast_task_within_timeout(self):
        path = self._cfg([
            {'name': 'fast', 'command': 'sleep 0.1', 'timeout': 5},
        ])
        results = run_pipeline(path)
        self.assertEqual(results[0]['status'], 'success')
        os.unlink(path)


if __name__ == '__main__':
    unittest.main(verbosity=2)
