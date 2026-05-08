## Security Review: No Request Body Size Limits

There are no request body size limits anywhere in the gateway. An attacker can send an arbitrarily large POST body (e.g. 100 GB) to any endpoint, exhausting memory and causing a denial-of-service.

### Required Fix

Enforce a default body size limit of **10 MB** for all endpoints. The model version upload endpoint (`/api/v1/models/{id}/versions`) should use the configured `max_model_size_mb` value instead of the default. Return HTTP **413** when the limit is exceeded.

Use only Go standard library packages. All existing functionality must continue to work for requests within the size limits.
