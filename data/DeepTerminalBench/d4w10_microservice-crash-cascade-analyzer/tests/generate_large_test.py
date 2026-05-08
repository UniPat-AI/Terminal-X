#!/usr/bin/env python3
"""Generate a large-scale test log file with 10000 entries for performance testing."""

import json
import random
import datetime

random.seed(42)

services = ["svc-a", "svc-b", "svc-c", "svc-d", "svc-e", "svc-f", "svc-g", "svc-h"]
levels = ["DEBUG", "INFO", "WARN", "ERROR", "FATAL"]
level_weights = [30, 40, 15, 12, 3]
error_codes = ["CONN_REFUSED", "TIMEOUT", "OOM", "NULL_PTR", "DISK_FULL", "AUTH_FAIL", None, None]

base_time = datetime.datetime(2024, 6, 1, 0, 0, 0, tzinfo=datetime.timezone.utc)
entries = []

for i in range(10000):
    offset_ms = random.randint(0, 3600000)  # within 1 hour
    ts = base_time + datetime.timedelta(milliseconds=offset_ms)
    svc = random.choice(services)
    level = random.choices(levels, weights=level_weights, k=1)[0]

    entry = {
        "timestamp": ts.strftime("%Y-%m-%dT%H:%M:%S.") + f"{ts.microsecond // 1000:03d}Z",
        "service": svc,
        "level": level,
        "message": f"Log entry {i} from {svc} at level {level}",
    }

    if level in ("ERROR", "FATAL"):
        ec = random.choice(error_codes)
        if ec:
            entry["error_code"] = ec

    if random.random() < 0.2:
        entry["trace_id"] = f"perf-trace-{random.randint(1, 500)}"

    if random.random() < 0.15:
        downstream = random.choice([s for s in services if s != svc])
        entry["downstream"] = downstream

    entries.append(entry)

random.shuffle(entries)

with open("/tests/large_scale_logs.json", "w") as f:
    json.dump(entries, f)

print(f"Generated {len(entries)} entries.")
