## Security Review: Missing Security Response Headers

The gateway does not set any security-related HTTP response headers. Responses are vulnerable to MIME-sniffing, click-jacking, and caching of sensitive data.

### Required Fix

Every response from the gateway must include the following headers:

- `X-Content-Type-Options: nosniff`
- `X-Frame-Options: DENY`
- `Strict-Transport-Security: max-age=63072000; includeSubDomains`

Additionally, responses from auth and admin endpoints (`/api/v1/auth/` and `/api/v1/admin/`) must also include:

- `Cache-Control: no-store`

All existing functionality must continue to work. This changes observable response behavior (new headers on every response).
