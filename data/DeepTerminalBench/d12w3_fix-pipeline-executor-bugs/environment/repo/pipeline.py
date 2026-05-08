"""
Task Pipeline Executor

Reads task definitions from a YAML configuration file and executes
shell commands in the correct dependency order with support for
task groups, conditional execution, weighted priority scheduling,
and environment variable propagation.
"""

import subprocess
import time
import yaml
import signal
import os
from typing import List, Dict, Any, Optional, Set, Tuple
from collections import defaultdict


class CycleError(ValueError):
    """Raised when a circular dependency is detected in the pipeline."""
    pass


class Task:
    """Represents a single task in the pipeline."""

    def __init__(self, name: str, command: str,
                 depends_on: Optional[List[str]] = None,
                 retries: int = 0, timeout: int = 300,
                 group: Optional[str] = None, priority: int = 100,
                 env: Optional[Dict[str, str]] = None,
                 allow_failure: bool = False):
        self.name = name
        self.command = command
        self.depends_on = depends_on or []
        self.retries = retries
        self.timeout = timeout
        self.group = group
        self.priority = priority
        self.env = env or {}
        self.allow_failure = allow_failure


class PipelineExecutor:
    """Executes a pipeline of tasks respecting dependencies and groups."""

    def __init__(self, config_path: str):
        self.tasks: Dict[str, Task] = {}
        self.results: List[Dict[str, Any]] = []
        self.global_env: Dict[str, str] = {}
        self._load_config(config_path)

    def _load_config(self, config_path: str):
        """Load pipeline configuration from a YAML file."""
        with open(config_path, 'r') as f:
            config = yaml.safe_load(f)

        self.global_env = config.get('env', {}) or {}

        for task_def in config.get('tasks', []):
            task = Task(
                name=task_def['name'],
                command=task_def['command'],
                depends_on=task_def.get('depends_on', []),
                retries=task_def.get('retries', 0),
                timeout=task_def.get('timeout', 300),
                group=task_def.get('group', None),
                priority=task_def.get('priority', 100),
                env=task_def.get('env', {}),
                allow_failure=task_def.get('allow_failure', False),
            )
            self.tasks[task.name] = task

    def _build_graph(self) -> Tuple[Dict[str, List[str]], Dict[str, int]]:
        """Build adjacency list (dep -> dependents) and in-degree map."""
        adjacency: Dict[str, List[str]] = defaultdict(list)
        in_degree: Dict[str, int] = {name: 0 for name in self.tasks}

        for name, task in self.tasks.items():
            for dep in task.depends_on:
                if dep in self.tasks:
                    adjacency[dep].append(name)
                    in_degree[name] += 1

        return dict(adjacency), in_degree

    def _topological_sort(self) -> List[str]:
        """
        Return tasks in execution order: topological sort with priority-based
        ordering within each level. Raises CycleError if cycles exist.
        """
        adjacency, in_degree = self._build_graph()

        # Collect nodes with in-degree 0 as the starting level
        ready = []
        for n in in_degree:
            if in_degree[n] == 0:
                t = self.tasks[n]
                ready.append((t.priority, t.name))
        ready.sort()

        order = []
        processed = 0

        while ready:
            # Pick the highest-priority (lowest number) ready task
            _, node = ready.pop(0)
            order.append(node)
            processed += 1

            newly_ready = []
            for neighbor in adjacency.get(node, []):
                in_degree[neighbor] -= 1
                if in_degree[neighbor] == 0:
                    t = self.tasks[neighbor]
                    newly_ready.append((t.priority, t.name))

            ready.extend(newly_ready)
            ready.sort()

        if processed != len(self.tasks):
            remaining = [n for n in self.tasks if n not in set(order)]
            raise CycleError(
                f"Circular dependency (cycle) detected among: {remaining}"
            )

        return order

    def _get_downstream(self, task_name: str) -> Set[str]:
        """Get all tasks that directly or transitively depend on task_name."""
        downstream: Set[str] = set()
        stack = [task_name]
        while stack:
            current = stack.pop()
            for name, task in self.tasks.items():
                if current in task.depends_on and name not in downstream:
                    downstream.add(name)
                    stack.append(name)
        return downstream

    def _get_group_members(self, group: Optional[str]) -> List[str]:
        """Get all task names belonging to a group."""
        if group is None:
            return []
        return [n for n, t in self.tasks.items() if t.group == group]

    def _build_task_env(self, task: Task) -> Dict[str, str]:
        """Build the environment variables for a task execution.

        Priority (highest to lowest):
        1. Task-specific env vars
        2. Global pipeline env vars
        3. OS environment
        """
        env = os.environ.copy()
        env.update(task.env)
        env.update(self.global_env)
        return env

    def _execute_single_attempt(self, task: Task) -> Tuple[bool, str, str]:
        """Run one attempt of a task. Returns (success, stdout, stderr)."""
        try:
            env = self._build_task_env(task)
            proc = subprocess.Popen(
                task.command,
                shell=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                preexec_fn=os.setsid,
                env=env,
            )
            try:
                stdout, stderr = proc.communicate(timeout=task.timeout)
            except subprocess.TimeoutExpired:
                os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
                proc.wait()
                return False, "", "timeout"

            return (proc.returncode == 0,
                    stdout.decode('utf-8', errors='replace'),
                    stderr.decode('utf-8', errors='replace'))
        except Exception as e:
            return False, "", str(e)

    def _execute_task(self, task: Task) -> Tuple[bool, int, float, str, str]:
        """
        Execute a task with retries.
        Returns (success, attempts_made, total_duration, last_stdout, last_stderr).
        """
        attempts = 0
        total_duration = 0.0
        max_attempts = task.retries + 1
        last_stdout = ""
        last_stderr = ""

        while attempts < max_attempts:
            attempts += 1
            start = time.time()
            ok, stdout, stderr = self._execute_single_attempt(task)
            total_duration += time.time() - start
            last_stdout = stdout
            last_stderr = stderr

            if ok:
                return True, attempts, total_duration, last_stdout, last_stderr

        return False, attempts, total_duration, last_stdout, last_stderr

    def _should_skip_for_deps(self, task: Task,
                               task_status: Dict[str, str]) -> bool:
        """
        Determine if a task should be skipped based on dependency status.

        A task should run only if ALL its dependencies completed successfully.
        However, if a dependency has allow_failure=True and it failed,
        that dependency is treated as satisfied (not blocking).
        """
        if not task.depends_on:
            return False

        for dep_name in task.depends_on:
            dep_status = task_status.get(dep_name)
            if dep_status == "success":
                continue
            # Check if the failed dependency allows failure
            dep_task = self.tasks.get(dep_name)
            if dep_task and task.allow_failure and dep_status == "failed":
                continue
            # Dependency not satisfied
            return True

        return False

    def run(self) -> List[Dict[str, Any]]:
        """Run the pipeline and return execution results."""
        order = self._topological_sort()

        task_status: Dict[str, str] = {}
        task_attempts: Dict[str, int] = {}
        task_duration: Dict[str, float] = {}
        task_output: Dict[str, Dict[str, str]] = {}
        skipped: Set[str] = set()
        cancelled: Set[str] = set()
        failed_groups: Set[str] = set()  # groups that have had a failure

        for task_name in order:
            task = self.tasks[task_name]

            # Check if cancelled due to group failure
            if task_name in cancelled:
                task_status[task_name] = "cancelled"
                task_attempts[task_name] = 0
                task_duration[task_name] = 0.0
                task_output[task_name] = {"stdout": "", "stderr": ""}
                continue

            # Check if skipped due to dependency failure
            if task_name in skipped:
                task_status[task_name] = "skipped"
                task_attempts[task_name] = 0
                task_duration[task_name] = 0.0
                task_output[task_name] = {"stdout": "", "stderr": ""}
                continue

            # Check dependency satisfaction
            if self._should_skip_for_deps(task, task_status):
                task_status[task_name] = "skipped"
                task_attempts[task_name] = 0
                task_duration[task_name] = 0.0
                task_output[task_name] = {"stdout": "", "stderr": ""}
                skipped.update(self._get_downstream(task_name))
                continue

            # Execute the task
            success, attempts, duration, stdout, stderr = \
                self._execute_task(task)

            task_output[task_name] = {"stdout": stdout, "stderr": stderr}

            if success:
                task_status[task_name] = "success"
                task_attempts[task_name] = attempts
                task_duration[task_name] = duration
            else:
                task_status[task_name] = "failed"
                task_attempts[task_name] = attempts
                task_duration[task_name] = duration

                # Propagate failure to downstream dependents
                # (only if this task does NOT have allow_failure set)
                if not task.allow_failure:
                    skipped.update(self._get_downstream(task_name))

                # Handle group cancellation
                if task.group and task.group not in failed_groups:
                    failed_groups.add(task.group)
                    if not task.allow_failure:
                        group_members = self._get_group_members(task.group)
                        for member in group_members:
                            if member != task_name and \
                                    member not in task_status:
                                cancelled.add(member)

        # Build results in execution order
        self.results = []
        for task_name in order:
            self.results.append({
                "name": task_name,
                "status": task_status.get(task_name, "skipped"),
                "attempts": task_attempts.get(task_name, 0),
                "duration": task_duration.get(task_name, 0.0),
            })

        return self.results


def run_pipeline(config_path: str) -> List[Dict[str, Any]]:
    """Convenience function to run a pipeline from a config file."""
    executor = PipelineExecutor(config_path)
    return executor.run()
