Update the meshrouter access logging and rate-limit accounting behavior:

**Queue timeout should also increment rate_limited**

When a connection times out waiting in the rate limiter queue, it currently increments only `queue_timeouts`. It should increment both `queue_timeouts` AND `rate_limited`. Immediate rejections (queue full or queue_depth=0) continue to increment only `rate_limited`.

**Retry fields in access log entries**

Every access log entry (success or failure) must include two new fields:
- `retried` (boolean): true if at least one retry attempt was made, false otherwise
- `retry_count` (integer): number of retry attempts made (0 if not retried)

These fields must appear in all entries regardless of result. The `get_access_log` IPC response must also include them.

**queue_wait_ms in rate-limit rejection log entries**

When a connection is rejected with result `rejected_rate_limit`, the access log entry must include:
- `queue_wait_ms` (integer): milliseconds the connection spent waiting in the queue before rejection

This field appears ONLY on `rejected_rate_limit` entries. Value is 0 for immediate rejections (no queue wait), and the actual wait duration for queue timeout rejections.
