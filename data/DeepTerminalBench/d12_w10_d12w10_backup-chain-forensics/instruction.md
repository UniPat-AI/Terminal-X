# Automated Backup Chain Integrity Forensics Pipeline

## Background

A backup infrastructure failure was discovered during a disaster recovery drill. Multiple backup chains across 6 services are broken, corrupted, or have policy violations. Your task is to build an automated forensics pipeline that validates all backup chains, cross-references multiple evidence sources, identifies all issues, and generates recovery plans.

All evidence is under `/app/evidence/`.

## Evidence Sources

### 1. `backup_manifests/` — 6 JSON files (one per service)

Each file (`db-primary.json`, `db-replica.json`, `app-data.json`, `config-store.json`, `media-assets.json`, `audit-logs.json`) contains a backup chain manifest:

```json
{
  "service": "service-name",
  "backup_type": "incremental",
  "base_backup": "full_YYYYMMDD_HHMMSS",
  "chain": [
    {
      "backup_id": "full_YYYYMMDD_HHMMSS",
      "type": "full|incremental",
      "timestamp": "ISO 8601 UTC",
      "size_bytes": N,
      "checksum_sha256": "hex_string",
      "parent_id": null | "backup_id",
      "status": "valid"
    }
  ]
}
```

**Known issues to detect:**
- Broken chains (an incremental references a parent_id that doesn't exist in the chain)
- Orphaned incrementals (parent backup missing entirely)
- Duplicate backup_ids within a single service's chain
- Future timestamps (backups claiming to be from the future)
- Chain completeness (can you walk from newest incremental back to a full backup?)

### 2. `checksums/` — SHA-256 checksum files

One `.sha256` file per service. Format: `sha256hash  filename`. Cross-reference these with manifest checksums — mismatches indicate post-backup corruption.

### 3. `job_logs/` — Backup job execution logs

~30+ log files. Each log covers one backup job execution. Formats:
- Success: `[timestamp] INFO: Backup job <id> completed. Duration: Ns. Size: NMB.`
- Failure: `[timestamp] ERROR: Backup job <id> FAILED: <reason>`
- Timeout: `[timestamp] WARN: Backup job <id> timed out after Ns`

**Cross-reference issues:**
- Some manifested backups have NO matching job log (missing evidence)
- Some job logs reference backup_ids NOT in any manifest (orphaned logs)
- Failed/timed-out jobs may still appear in manifests (questionable data)

### 4. `retention_policies.yaml` — Retention rules per service

Defines: `full_retention_days`, `incremental_retention_days`, `min_full_backups`, `max_chain_length` per service. Also global storage limits and alert thresholds. Use `reference_date` as the "current" date for retention calculations.

### 5. `storage_usage.csv` — Daily storage snapshots

10 days x 6 services. Columns: `date,service,used_bytes,allocated_bytes,backup_count`. Use for storage trend analysis and forecasting.

### 6. `restore_tests.json` — 15 restore test results

Each has: `test_id`, `service`, `backup_id`, `timestamp`, `status` (success/failed/partial), `duration_sec`, `data_verified`, `error_message`, `restored_size_bytes`. Cross-reference with chain analysis and checksum verification.

### 7. `schedule.cron` — Expected backup schedule

Standard crontab format. Compare expected schedule against actual manifests to find missed backups (scheduled but never ran) and schedule gaps.

## Output Files (under `/app/output/`)

### 1. `chain_analysis.json`

Per-service backup chain analysis:
```json
{
  "services": {
    "service-name": {
      "chain_complete": true|false,
      "chain_length": N,
      "missing_links": ["backup_id_of_missing_parent", ...],
      "orphaned_backups": ["backup_id_with_missing_parent", ...],
      "duplicate_ids": ["backup_id", ...],
      "future_timestamps": ["backup_id", ...],
      "oldest_restorable_point": "ISO 8601 UTC or null",
      "newest_backup": "ISO 8601 UTC or null",
      "full_backup_count": N,
      "incremental_count": N
    }
  },
  "summary": {
    "total_chains": 6,
    "complete_chains": N,
    "broken_chains": N,
    "total_backups": N,
    "total_issues": N
  }
}
```

A chain is "complete" if every incremental's parent_id exists in the chain and all incrementals can trace back to a full backup. A chain is "broken" if any incremental references a missing parent. "orphaned_backups" lists backup_ids whose parent_id doesn't exist in the chain. "missing_links" lists the parent_ids that are referenced but don't exist. "oldest_restorable_point" is the timestamp of the oldest backup that is part of a complete sub-chain starting from a full backup (ignoring backups in broken parts of the chain).

### 2. `integrity_report.json`

```json
{
  "checksum_verification": {
    "service-name": {
      "total_checked": N,
      "matches": N,
      "mismatches": [
        {
          "backup_id": "...",
          "manifest_checksum": "...",
          "file_checksum": "..."
        }
      ]
    }
  },
  "job_log_correlation": {
    "service-name": {
      "manifested_with_log": N,
      "manifested_without_log": ["backup_id", ...],
      "orphaned_logs": ["backup_id_from_log", ...],
      "failed_jobs": ["backup_id", ...],
      "timed_out_jobs": ["backup_id", ...]
    }
  },
  "restore_test_correlation": {
    "service-name": {
      "tests_run": N,
      "passed": N,
      "failed": N,
      "partial": N,
      "failed_details": [
        {
          "test_id": "...",
          "backup_id": "...",
          "error": "..."
        }
      ]
    }
  },
  "per_service_integrity_score": {
    "service-name": 0.85
  }
}
```

The integrity score (0-1) per service is calculated as: `(successful_checks / total_checks)` where checks include checksum matches, successful job logs, successful restore tests, and chain completeness. Weight: checksum verification 30%, job log success 20%, restore test success 30%, chain completeness 20%.

### 3. `policy_violations.json`

```json
{
  "violations": [
    {
      "service": "...",
      "violation_type": "exceeded_retention|insufficient_full_backups|chain_too_long|missing_checksum|storage_threshold_exceeded|future_timestamp|missed_scheduled_backup",
      "severity": "critical|warning|info",
      "description": "...",
      "backup_id": "..." or null,
      "details": {}
    }
  ],
  "summary": {
    "total_violations": N,
    "by_severity": {
      "critical": N,
      "warning": N,
      "info": N
    },
    "by_service": {
      "service-name": N
    }
  }
}
```

Severity rules:
- `critical`: broken chain, storage threshold exceeded, insufficient full backups for audit-logs
- `warning`: exceeded retention, chain too long, missed scheduled backup, future timestamp
- `info`: orphaned logs, duplicate backup_ids (if data is consistent)

### 4. `recovery_plan.json`

```json
{
  "recovery_steps": [
    {
      "priority": 1,
      "service": "...",
      "action": "...",
      "reason": "...",
      "estimated_duration_sec": N,
      "estimated_storage_bytes": N,
      "prerequisites": ["..."]
    }
  ],
  "service_priority_order": ["audit-logs", "db-primary", ...],
  "estimated_total_recovery_time_sec": N,
  "estimated_additional_storage_bytes": N
}
```

Priority ordering:
1. audit-logs first (compliance-critical)
2. db-primary (primary database)
3. db-replica
4. app-data
5. config-store
6. media-assets

For broken chains: identify the last valid full backup, recommend re-running incrementals from that point. For corrupted backups: recommend re-backup from source. For policy violations: recommend config/schedule adjustments.

### 5. `storage_forecast.json`

```json
{
  "per_service": {
    "service-name": {
      "current_used_bytes": N,
      "allocated_bytes": N,
      "utilization_pct": N,
      "daily_growth_bytes": N,
      "days_until_full": N or null,
      "trend": "increasing|stable|decreasing"
    }
  },
  "total": {
    "current_used_bytes": N,
    "max_total_bytes": 107374182400,
    "utilization_pct": N,
    "daily_growth_bytes": N,
    "days_until_threshold": N or null
  },
  "cleanup_recommendations": [
    {
      "service": "...",
      "action": "...",
      "backup_ids": ["..."],
      "estimated_savings_bytes": N,
      "reason": "..."
    }
  ],
  "projected_savings_bytes": N
}
```

Use linear regression on storage_usage.csv to compute daily growth rate per service. "days_until_full" is days until `used_bytes >= allocated_bytes`. "days_until_threshold" is days until total used exceeds `max_total_storage_bytes * alert_threshold_pct / 100`. Cleanup recommendations should target expired backups (past retention window) and backups in broken chains that can't be used for restore.

## Requirements

- All output JSON must be pretty-printed with 2-space indent
- All timestamps in output must be ISO 8601 UTC ending in 'Z'
- Float values rounded to 4 decimal places
- The pipeline must handle all edge cases in the evidence data
- Cross-reference ALL sources: manifests vs checksums vs job logs vs restore tests vs schedule
