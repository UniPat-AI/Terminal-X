The `mlpipe` tool needs model checkpoint and rollback support. When performing migrations or experiments, users need the ability to save model state and roll back to a known-good version if something goes wrong.

**Requirements:**

1. **`mlpipe checkpoint <model> [--name <name>]`**: Save the current model state as a named checkpoint.
   - Creates a subdirectory `.checkpoints/<name>/` inside the model directory
   - Copies `weights.bin`, `model.meta`, and `pipeline.cfg` into the checkpoint directory
   - If `--name` is not provided, generate a name from the current timestamp: `cp-YYYYMMDD-HHMMSS`
   - Print "checkpoint '<name>' created for '<model>'"
   - If a checkpoint with the same name already exists, exit 1 with "checkpoint already exists"

2. **`mlpipe checkpoints <model>`**: List all checkpoints for a model.
   - Output one checkpoint per line: `<name>  <timestamp>` where timestamp is the directory modification time formatted as `YYYY-MM-DD HH:MM:SS`
   - Sort by timestamp (oldest first)
   - If no checkpoints exist, print "no checkpoints"
   - If model not found, exit 1 with "not found"

3. **`mlpipe rollback <model> --to <checkpoint_name>`**: Restore a model from a checkpoint.
   - Copy all files from `.checkpoints/<name>/` back to the model directory (overwriting current files)
   - Print "rolled back '<model>' to checkpoint '<name>'"
   - The checkpoint is NOT deleted after rollback (can be reused)
   - If checkpoint name doesn't exist, exit 1 with "checkpoint not found"
   - If model not found, exit 1 with "not found"

4. **Interaction with other commands**:
   - `mlpipe clone` should NOT copy checkpoints (the clone starts fresh)
   - `mlpipe export` exports the current state only (not checkpoints)
   - `mlpipe info <model>` should now include the number of checkpoints (e.g., "Checkpoints: 3")

**Error cases:**
- All commands with nonexistent model: exit 1, "not found"
- `checkpoint` with duplicate name: exit 1, "checkpoint already exists"
- `rollback` with nonexistent checkpoint: exit 1, "checkpoint not found"
