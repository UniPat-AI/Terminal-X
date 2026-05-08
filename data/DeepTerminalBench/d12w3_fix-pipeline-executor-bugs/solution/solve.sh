#!/bin/bash
set -e

# The buggy pipeline executor is in /app/repo/pipeline.py.
# Three bugs need to be fixed:

# Bug 1: _should_skip_for_deps checks task.allow_failure (the current task's flag)
# instead of dep_task.allow_failure (the dependency's flag).
# Fix: change task.allow_failure to dep_task.allow_failure
sed -i 's/if dep_task and task.allow_failure and dep_status/if dep_task and dep_task.allow_failure and dep_status/' /app/repo/pipeline.py

# Bug 2: _build_task_env applies updates in wrong order.
# Currently: env.update(task.env) then env.update(self.global_env)
# This means global env overrides task env, but spec says task > global.
# Fix: swap the two update calls.
python3 << 'PYFIX'
with open('/app/repo/pipeline.py', 'r') as f:
    content = f.read()

old = """        env = os.environ.copy()
        env.update(task.env)
        env.update(self.global_env)"""

new = """        env = os.environ.copy()
        env.update(self.global_env)
        env.update(task.env)"""

content = content.replace(old, new)

with open('/app/repo/pipeline.py', 'w') as f:
    f.write(content)
PYFIX

# Bug 3: Group cancellation - failed_groups.add(task.group) is placed before
# the "if not task.allow_failure" check. When an allow_failure task fails first
# in a group, it adds the group to failed_groups. Then when a non-allow_failure
# task fails in the same group, "task.group not in failed_groups" is False so
# group cancellation is skipped.
# Fix: move failed_groups.add inside the "if not task.allow_failure" block.
python3 << 'PYFIX2'
with open('/app/repo/pipeline.py', 'r') as f:
    content = f.read()

old = """                # Handle group cancellation
                if task.group and task.group not in failed_groups:
                    failed_groups.add(task.group)
                    if not task.allow_failure:
                        group_members = self._get_group_members(task.group)"""

new = """                # Handle group cancellation
                if task.group and not task.allow_failure:
                    if task.group not in failed_groups:
                        failed_groups.add(task.group)
                        group_members = self._get_group_members(task.group)"""

content = content.replace(old, new)

with open('/app/repo/pipeline.py', 'w') as f:
    f.write(content)
PYFIX2

mkdir -p /logs/agent
cp /app/repo/pipeline.py /logs/agent/pipeline.py
echo "Fixed 3 bugs in pipeline.py" > /logs/agent/fix_summary.txt
