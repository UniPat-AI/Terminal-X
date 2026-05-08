The model registry needs to evolve from its flat-file format to JSON to support richer metadata like tags. This is a breaking internal format change.

**Requirements:**

1. **Registry format migration** (pipe-delimited → JSON):
   - Change registry storage from `registry.idx` (pipe-delimited) to `registry.json` (JSON array)
   - Auto-migration: when `loadRegistry` is called, if `registry.json` doesn't exist but `registry.idx` does, read the old format and write `registry.json`
   - After auto-migration, the old `registry.idx` is left in place (not deleted)
   - All writes now go to `registry.json`
   - JSON format per model entry:
     ```json
     {"name": "...", "path": "...", "type": "...", "version": 1, "created": "...", "tags": []}
     ```
   - If neither file exists, start with an empty registry

2. **`mlpipe tag <model> <tag>`**: Add a tag to a model. Tags are lowercase strings (letters, digits, hyphens). If the tag already exists on the model, do nothing (idempotent). Print "tagged '<model>' with '<tag>'" on success. If model not found, exit 1 with "not found".

3. **`mlpipe untag <model> <tag>`**: Remove a tag from a model. If the tag is not present on the model, print "tag not found" and exit 1. Otherwise print "removed tag '<tag>' from '<model>'". If model not found, exit 1 with "not found".

4. **`mlpipe search [--tag <tag>] [--name <pattern>]`**: Search/filter models.
   - `--name` uses case-insensitive substring match on model name
   - `--tag` filters to models that have the specified tag
   - Both flags can be combined (AND logic)
   - With no flags, list all models (same as `list` but one name per line)
   - Output: one model name per line, sorted alphabetically

5. **Updated `mlpipe list`**: After each model name, show its tags in parentheses if it has any. Example: `linear_v1 (production, tested)`. Models with no tags show no parentheses.

**Important**: All existing commands (run, info, export, import, clone, migrate, compat, stats, diff, batch, register, remove) must continue working correctly after the registry format change. The auto-migration must be transparent — no user intervention required.

**Error cases:**
- `tag`/`untag` with model not found: exit 1, "not found"
- `untag` with tag not present: exit 1, "tag not found"
