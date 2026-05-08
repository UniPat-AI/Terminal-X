## Security Review: Unsanitized User Input in Audit Logs

User-supplied data is written directly into audit log entries without any sanitization. An attacker can inject control characters (carriage returns, null bytes, ANSI escape sequences) to perform log injection or confuse log parsers. Very long strings can flood audit logs and cause excessive memory usage, potentially leading to denial of service.

### Required Fix

Before storing any user-supplied detail string in an audit log entry, sanitize it:

- **Strip control characters**: remove any byte below `0x20`, **except** space (`0x20`).
- **Truncate** to a maximum of **256 characters**. If truncated, append `"...[truncated]"` to indicate the string was cut.

Apply sanitization (control character removal) before truncation, so the 256-character limit applies to the cleaned string. Use only Go standard library packages. All existing audit functionality must continue to work -- normal detail strings should pass through unchanged apart from sanitization of any control characters.
