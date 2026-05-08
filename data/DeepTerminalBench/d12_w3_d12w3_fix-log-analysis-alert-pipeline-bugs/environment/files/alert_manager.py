"""Alert Manager Module - Manages alert lifecycle, deduplication, and escalation."""

import json
import os
import hashlib
from datetime import datetime, timedelta
from dataclasses import dataclass, field, asdict
from typing import List, Dict, Optional


@dataclass
class Alert:
    alert_id: str
    priority: str           # P1, P2, P3, P4
    status: str             # active, acknowledged, resolved, escalated
    pattern_type: str
    severity: str
    service: str
    message: str
    created_at: str
    updated_at: str
    details: dict = field(default_factory=dict)
    escalation_count: int = 0


# BUG 5: Priority mapping is reversed (critical→P4, low→P1)
SEVERITY_TO_PRIORITY = {
    'critical': 'P4',
    'high': 'P3',
    'medium': 'P2',
    'low': 'P1'
}


def _generate_alert_id(detection):
    """Generate a unique-ish alert ID from detection details."""
    key = f"{detection.pattern_type}_{detection.details}"
    return hashlib.md5(key.encode()).hexdigest()[:12]


def _get_dedup_key(detection):
    """Generate deduplication key for a detection."""
    details = detection.details.copy()
    # Remove time-varying fields
    details.pop('window_start', None)
    details.pop('window_end', None)
    return f"{detection.pattern_type}:{json.dumps(details, sort_keys=True)}"


class AlertManager:
    def __init__(self, state_file='alert_state.json', cooldown_minutes=30):
        self.state_file = state_file
        self.cooldown_minutes = cooldown_minutes
        self.alerts = {}
        self.dedup_cache = {}  # dedup_key -> last_alert_time
        self._load_state()

    def _load_state(self):
        """Load alert state from file."""
        if os.path.exists(self.state_file):
            try:
                with open(self.state_file, 'r') as f:
                    data = json.load(f)
                    self.alerts = data.get('alerts', {})
                    raw_cache = data.get('dedup_cache', {})
                    self.dedup_cache = {}
                    for k, v in raw_cache.items():
                        try:
                            self.dedup_cache[k] = datetime.fromisoformat(v)
                        except (ValueError, TypeError):
                            pass
            except (json.JSONDecodeError, IOError):
                self.alerts = {}
                self.dedup_cache = {}

    def _save_state(self):
        """Save alert state to file."""
        data = {
            'alerts': self.alerts,
            'dedup_cache': {k: v.isoformat() for k, v in self.dedup_cache.items()},
            'last_updated': datetime.now().isoformat()
        }
        os.makedirs(os.path.dirname(self.state_file) if os.path.dirname(self.state_file) else '.', exist_ok=True)
        with open(self.state_file, 'w') as f:
            json.dump(data, f, indent=2, default=str)

    def _is_duplicate(self, detection):
        """Check if a detection is a duplicate within cooldown period."""
        dedup_key = _get_dedup_key(detection)
        if dedup_key in self.dedup_cache:
            last_time = self.dedup_cache[dedup_key]
            elapsed_seconds = (datetime.now() - last_time).total_seconds()
            # BUG 6: Compares seconds directly against cooldown_minutes
            # Should convert to minutes first: elapsed_seconds / 60 < self.cooldown_minutes
            if elapsed_seconds < self.cooldown_minutes:
                return True
        return False

    def _classify_priority(self, detection, service_criticality=None):
        """Map detection severity to alert priority."""
        base_priority = SEVERITY_TO_PRIORITY.get(detection.severity, 'P3')

        # Boost priority for critical services
        if service_criticality == 'critical' and base_priority in ('P3', 'P4'):
            # Upgrade by one level
            upgrade = {'P4': 'P3', 'P3': 'P2'}
            base_priority = upgrade.get(base_priority, base_priority)

        return base_priority

    def process_detections(self, detections, service_criticality_map=None):
        """Process detections and create/update alerts."""
        if service_criticality_map is None:
            service_criticality_map = {}

        new_alerts = []
        deduplicated = 0

        for detection in detections:
            if self._is_duplicate(detection):
                deduplicated += 1
                continue

            # Update dedup cache
            dedup_key = _get_dedup_key(detection)
            self.dedup_cache[dedup_key] = datetime.now()

            # Get service from detection details
            services = detection.details.get('services', [])
            service = services[0] if services else 'unknown'
            service_crit = service_criticality_map.get(service)

            priority = self._classify_priority(detection, service_crit)
            alert_id = _generate_alert_id(detection)
            now = datetime.now().isoformat()

            alert = {
                'alert_id': alert_id,
                'priority': priority,
                'status': 'active',
                'pattern_type': detection.pattern_type,
                'severity': detection.severity,
                'service': service,
                'message': self._format_alert_message(detection),
                'created_at': now,
                'updated_at': now,
                'details': detection.details,
                'escalation_count': 0
            }

            self.alerts[alert_id] = alert
            new_alerts.append(alert)

        self._save_state()
        return new_alerts, deduplicated

    def _format_alert_message(self, detection):
        """Format a human-readable alert message."""
        if detection.pattern_type == 'rate_spike':
            return (f"Rate spike detected: {detection.details.get('current_count', 0)} events "
                    f"(avg: {detection.details.get('rolling_average', 0)})")
        elif detection.pattern_type == 'error_burst':
            return (f"Error burst: {detection.details.get('error_count', 0)} errors "
                    f"in {detection.details.get('services', ['unknown'])}")
        elif detection.pattern_type == 'repeated_message':
            msg = detection.details.get('message', '')[:80]
            return f"Repeated message ({detection.details.get('count', 0)}x): {msg}"
        elif detection.pattern_type == 'pattern_match':
            return (f"Pattern match '{detection.details.get('pattern_name', '')}': "
                    f"{detection.details.get('match_count', 0)} matches")
        return f"Detection: {detection.pattern_type}"

    def check_escalations(self, escalation_minutes=15):
        """Check for alerts that need escalation."""
        escalated = []
        now = datetime.now()

        for alert_id, alert in self.alerts.items():
            if alert['status'] != 'active':
                continue
            if alert['priority'] != 'P1':
                continue

            created = datetime.fromisoformat(alert['created_at'])
            elapsed = (now - created).total_seconds() / 60

            if elapsed >= escalation_minutes:
                alert['status'] = 'escalated'
                alert['escalation_count'] += 1
                alert['updated_at'] = now.isoformat()
                escalated.append(alert)

        if escalated:
            self._save_state()

        return escalated

    def get_statistics(self):
        """Get alert statistics."""
        stats = {
            'total': len(self.alerts),
            'by_priority': {},
            'by_status': {},
            'by_service': {},
            'by_type': {}
        }

        for alert in self.alerts.values():
            p = alert.get('priority', 'unknown')
            stats['by_priority'][p] = stats['by_priority'].get(p, 0) + 1

            s = alert.get('status', 'unknown')
            stats['by_status'][s] = stats['by_status'].get(s, 0) + 1

            svc = alert.get('service', 'unknown')
            stats['by_service'][svc] = stats['by_service'].get(svc, 0) + 1

            t = alert.get('pattern_type', 'unknown')
            stats['by_type'][t] = stats['by_type'].get(t, 0) + 1

        return stats
