## Security Review: Plaintext Password Storage

During a security audit of the ML Model Serving Gateway, a **critical** vulnerability was found: user passwords are stored in plaintext. If the persisted state file is ever compromised -- via path traversal, backup leak, or unauthorized filesystem access -- every user's password is immediately exposed. This is a fundamental violation of security best practices and would fail any compliance audit (SOC2, HIPAA, PCI-DSS).

### Required Fix

All passwords must be hashed before storage using SHA-256 with a unique per-user random salt (minimum 16 bytes). The salt and hash should be stored together in the format `hex(salt):hex(hash)`. The login flow must recompute the hash from the provided password and stored salt, and compare the result to the stored hash using constant-time comparison to prevent timing attacks.

Use only Go standard library packages. Do not add any external dependencies.

All existing API behavior must remain unchanged -- registration, login, and all authenticated endpoints must continue to work exactly as before. No changes to request/response formats.
