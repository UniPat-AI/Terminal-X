There's currently no way to remove old pipeline runs from the system. Over time, this leads to clutter in the run listing and history.

Add a `pipeline delete` command that removes a pipeline run by its ID.

Command format: `nexus pipeline delete <run-id>`

Behavior:
- If the run exists, delete it from storage so it no longer appears in `pipeline list`, `pipeline history`, or `pipeline status`
- Output a JSON object: `{"deleted": "<run-id>"}`
- Exit code 0 on success
- If the run ID doesn't exist, print an error to stderr and exit with code 1
