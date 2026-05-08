## Security Review: Webhook URL Allows SSRF Against Internal Services

The webhook creation endpoint accepts an arbitrary URL from the user without meaningful validation. When a webhook fires, the server makes an HTTP request to the user-supplied URL from within the server's network context. An attacker can point the webhook URL at internal services (e.g., cloud metadata endpoints, internal admin panels, local databases) and exfiltrate data or perform actions as the gateway server. This is a Server-Side Request Forgery (SSRF) vulnerability.

### Required Fix

When creating a webhook, validate the URL and reject:

- Non-HTTP/HTTPS schemes (e.g., `file://`, `ftp://`, `gopher://`).
- URLs with `localhost` or `127.0.0.1` as the hostname.
- URLs that resolve to private/internal IP ranges: `127.0.0.0/8`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`.
- URLs with IPs in dotted notation that fall within the above ranges.

Return HTTP **400** with a JSON error body describing why the URL was rejected. Use only Go standard library packages. All existing webhook functionality must continue to work for valid external URLs.
