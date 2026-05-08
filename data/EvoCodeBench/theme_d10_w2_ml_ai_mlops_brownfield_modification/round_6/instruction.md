Pipelines need organizational metadata. A team running dozens of pipelines a day can't identify runs without labels.

Add pipeline tags and description:
- `tags` field on pipeline configuration (array of strings). Tags are copied to the run output. If no tags are specified, the field should be an empty array `[]` in the run JSON (not absent).
- `description` field on pipeline configuration (string). Also copied to the run output.

Enhance the history command:
- `nexus pipeline history <name> --tag <tag>` filters runs to only those whose tags include the given tag.
- The history entries should include `tags` and `description` fields.
- The `--tag` filter can be combined with the existing `--status` filter (both must match).
