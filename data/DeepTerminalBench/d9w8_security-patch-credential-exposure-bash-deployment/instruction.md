A secrets scanner just flagged the Bash deployment toolkit at `/app/deploy/` for a range of credential exposure problems. This toolkit handles application deployment, database migration, and post-deploy health checks. During the incident review, it became clear that secrets were being leaked to log files, baked into version-controlled config templates, and passed around over insecure channels.

Here is the project layout:

```
/app/deploy/
├── deploy.sh            -- main deployment orchestrator
├── db_migrate.sh        -- database migration runner
├── healthcheck.sh       -- post-deploy health verification
├── rollback.sh          -- deployment rollback logic
├── lib/
│   ├── config.sh        -- configuration loader (sources env files)
│   ├── logging.sh       -- logging functions
│   ├── crypto.sh        -- encryption/decryption helpers
│   └── notify.sh        -- Slack/email notification sender
├── config/
│   ├── production.env   -- production environment variables
│   ├── staging.env      -- staging environment variables
│   └── template.env     -- config template with placeholder values
├── secrets/
│   ├── db_password.enc  -- encrypted DB password (GPG-encrypted)
│   ├── api_key.enc      -- encrypted API key
│   └── tls_cert.pem     -- TLS certificate (should be 0600)
└── logs/
    └── deploy.log       -- deployment log file
```

There are 10 issues that need fixing. Here they are, along with what the correct remediation looks like:

**1. Secrets in command-line arguments.** `db_migrate.sh` passes the database password directly to `psql` via `-W $DB_PASSWORD`, which shows up in `/proc/*/cmdline` and `ps` output. Switch to the `PGPASSWORD` environment variable or a `.pgpass` file instead.

**2. Secrets logged in plaintext.** The logging functions in `logging.sh` (`log_info()`, `log_debug()`) write their arguments straight to `/app/deploy/logs/deploy.log`. Several callers pass strings that contain secrets (e.g., `log_debug "Connecting with password: $DB_PASSWORD"`). The logging functions need to detect and mask values matching known secret variable names -- specifically `DB_PASSWORD`, `API_KEY`, `SMTP_PASSWORD`, `SLACK_WEBHOOK`, and `ENCRYPTION_KEY` -- replacing them with `****`.

**3. World-readable environment files.** Both `production.env` and `staging.env` contain secrets but are mode `0644`. They need to be `0600`. On top of that, `config.sh:load_config()` should verify the file permissions before sourcing and refuse to continue if the group or other bits are non-zero.

**4. Real secrets in the template file.** `config/template.env` was supposed to hold placeholders, but someone accidentally left actual production credentials in it. Scrub every secret value and replace it with `CHANGEME_<KEY_NAME>`. Then add a validation function in `config.sh` that refuses to proceed if any loaded config value starts with `CHANGEME_`.

**5. Predictable temp file names.** `deploy.sh` creates temporary files using names like `/tmp/deploy_$USER_*.tar.gz`. This is a classic symlink attack vector (CWE-377). Use `mktemp` with a proper template.

**6. No encryption verification.** `crypto.sh:decrypt_secret()` calls `gpg --decrypt` but never checks the exit code. If decryption fails or the signature is invalid, the function silently returns garbage. It needs to check the GPG exit code and abort on failure.

**7. Webhook URL in process listing.** `notify.sh:send_slack_notification()` passes the Slack webhook URL as a curl argument, making it visible to anyone running `ps`. Pass the URL through `--config -` or a temporary file with restricted permissions instead.

**8. Disabled certificate validation.** `healthcheck.sh` uses `curl -k`, which skips all TLS certificate checks. Remove the `-k` flag and use `--cacert /app/deploy/secrets/tls_cert.pem` for proper validation.

**9. TLS key permissions too open.** `secrets/tls_cert.pem` is currently `0644`. Set it to `0600`.

**10. Unconditional `set -x`.** `deploy.sh` has `set -x` at the top, which echoes every command -- including interpolated secrets -- to stderr and the log. Only enable it when a `DEBUG` environment variable is explicitly set to `true`. Even in debug mode, the secret masking in `logging.sh` should prevent plaintext secrets from reaching the log.

Once everything is patched:

- Running `bash -n deploy.sh db_migrate.sh healthcheck.sh rollback.sh lib/*.sh` must produce no syntax errors.
- The deployment flow still needs to work: `deploy.sh` calls `db_migrate.sh`, then `healthcheck.sh`.
- No secret values should appear anywhere in `logs/deploy.log` after a deployment run.
- `template.env` must contain only placeholder values.
- Every file under `secrets/` must have mode `0600`.
- There must be no `curl -k` or unconditional `set -x` left in the codebase.

Write `/app/fix_report.md` documenting each fix in this format:

```
## VUL-<N>: <title>
- File: <path>
- Function: <function_name> (if applicable)
- CWE: CWE-<number>
- Root cause: <1-2 sentences>
- Fix applied: <1-2 sentences>
- Verification: <how to verify the fix>
```
