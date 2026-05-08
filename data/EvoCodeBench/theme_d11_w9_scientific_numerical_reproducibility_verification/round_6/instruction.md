/app is the NumeriForge scientific experiment platform. Review `/app/docs/legacy_api.md` for the current interface and `/app/docs/reproducibility_spec.md` for the full reproducibility requirements.

Add a result tagging system to support organizing and filtering experiment results:

**Tagging on Run**

- The `run` command must accept a `--tag key=value` flag (repeatable) that attaches arbitrary tags to the experiment result.
- Tags must be stored in the result metadata with a `tag_` prefix. For example, `--tag env=prod` stores `tag_env=prod` in metadata.
- Multiple tags can be specified: `--tag env=prod --tag version=1.2`

**Filtered Listing**

- The `list` command must accept a `--tag key=value` flag that filters results to only show those with a matching tag.
- The filter checks metadata for `tag_<key>` equal to `<value>`.
- When no `--tag` filter is specified, listing behavior is unchanged.

**Tag Display in Export**

- The JSON export must include a top-level `tags` object that aggregates all tag metadata (without the `tag_` prefix). For example, if metadata contains `tag_env=prod` and `tag_version=1.2`, the export should have `"tags": {"env": "prod", "version": "1.2"}`.
- If there are no tags, the `tags` field should be omitted or null.

All existing functionality must continue to work unchanged.
