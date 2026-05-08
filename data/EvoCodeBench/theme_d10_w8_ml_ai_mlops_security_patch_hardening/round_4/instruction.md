## Security Review: Model Name Input Validation Missing

Model names are accepted without any validation. A user can supply path traversal sequences (`../../etc/passwd`), shell metacharacters (`;rm -rf /`), or absurdly long strings as a model name. This is a classic injection vector.

### Required Fix

When creating a model, validate the name and reject:

- Empty names.
- Names longer than **128** characters.
- Names containing path separators (`/` or `\`).
- Names containing shell metacharacters: `;`, `|`, `&`, `$`, `` ` ``.
- Names containing `..` sequences.

Return HTTP **400** with a descriptive error message for any invalid name. All existing functionality must continue to work for valid model names.
