## Security Review: No Rate Limiting on Authentication Endpoints

The `/api/v1/auth/login` and `/api/v1/auth/register` endpoints accept an unlimited number of requests from any single IP address. An attacker can perform brute-force credential stuffing attacks at an unlimited rate, or abuse registration to flood the user database.

### Required Fix

Enforce per-IP rate limits on authentication endpoints:

- **Login** (`/api/v1/auth/login`): **5 requests per 60 seconds** per source IP.
- **Register** (`/api/v1/auth/register`): **3 requests per 60 seconds** per source IP.

When the limit is exceeded, return HTTP **429** with the JSON body `{"error":"rate limit exceeded"}`.

Rate limiting must not affect non-auth endpoints. Login and register limits should be tracked independently (they must not share a bucket). Use only Go standard library packages. All existing functionality must continue to work for requests within the rate limits.
