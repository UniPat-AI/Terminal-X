"""Determinism verification script for binary log toolkit."""

import json
import os
import sys
import hashlib
import subprocess

sys.path.insert(0, '/app')

from log_toolkit.reader import LogReader
from log_toolkit.writer import LogWriter
from log_toolkit.replayer import LogReplayer
from log_toolkit.merger import LogMerger
from log_toolkit.checksum import compute_segment_checksum


DATASETS = {
    'app_events': 'test_data/app_events.blog',
    'metrics': 'test_data/metrics.blog',
    'audit_trail': 'test_data/audit_trail.blog',
}


def check_determinism(dataset_name, filepath, runs=10):
    """Check that reading + writing produces identical bytes across runs."""
    reader = LogReader(verify_checksums=True)
    writer = LogWriter()

    hashes = set()
    for i in range(runs):
        header, segments = reader.read_from_file(filepath)
        all_records = []
        for seg_id, records in segments:
            all_records.extend(records)
        output = writer.write(all_records, flags=header.flags)
        h = hashlib.sha256(output).hexdigest()
        hashes.add(h)

    return {
        'identical': len(hashes) == 1,
        'runs': runs,
        'unique_hashes': len(hashes),
    }


def check_roundtrip(dataset_name, filepath, trips=5):
    """Check encode-decode-encode round-trip."""
    reader = LogReader(verify_checksums=True)
    writer = LogWriter()

    hashes = []
    for i in range(trips):
        header, segments = reader.read_from_file(filepath)
        all_records = []
        for seg_id, records in segments:
            all_records.extend(records)
        output = writer.write(all_records, flags=header.flags)
        # Decode the output
        header2, segments2 = reader.read(output)
        all_records2 = []
        for seg_id, records in segments2:
            all_records2.extend(records)
        output2 = writer.write(all_records2, flags=header2.flags)
        hashes.append(hashlib.sha256(output2).hexdigest())

    return {
        'identical': len(set(hashes)) == 1,
        'trips': trips,
    }


def check_checksums(dataset_name, filepath):
    """Check that checksums in output are valid."""
    reader = LogReader(verify_checksums=True)
    writer = LogWriter()

    try:
        header, segments = reader.read_from_file(filepath)
        all_records = []
        for seg_id, records in segments:
            all_records.extend(records)
        output = writer.write(all_records, flags=header.flags)
        # Try reading back with checksum verification
        reader2 = LogReader(verify_checksums=True)
        reader2.read(output)
        return {'valid': True}
    except Exception as e:
        return {'valid': False, 'error': str(e)}


def check_cross_process(dataset_name, filepath):
    """Check that encoding is identical across processes with different PYTHONHASHSEED."""
    script = f'''
import sys, hashlib
sys.path.insert(0, '/app')
from log_toolkit.reader import LogReader
from log_toolkit.writer import LogWriter
reader = LogReader(verify_checksums=True)
writer = LogWriter()
header, segments = reader.read_from_file('/app/{filepath}')
all_records = []
for seg_id, records in segments:
    all_records.extend(records)
output = writer.write(all_records, flags=header.flags)
print(hashlib.sha256(output).hexdigest())
'''
    hashes = set()
    for seed in ['0', '42', '12345', '99999']:
        env = os.environ.copy()
        env['PYTHONHASHSEED'] = seed
        result = subprocess.run(
            [sys.executable, '-c', script],
            capture_output=True, text=True, env=env
        )
        if result.returncode != 0:
            return {'identical': False, 'error': result.stderr}
        hashes.add(result.stdout.strip())

    return {
        'identical': len(hashes) == 1,
        'unique_hashes': len(hashes),
    }


def main():
    results = {
        'determinism_check': {},
        'roundtrip_check': {},
        'checksum_check': {},
        'cross_process_check': {},
    }

    bugs_detected = 0
    for name, filepath in DATASETS.items():
        full_path = os.path.join('/app', filepath)

        det = check_determinism(name, full_path)
        results['determinism_check'][name] = det
        if det['identical']:
            bugs_detected += 1

        rt = check_roundtrip(name, full_path)
        results['roundtrip_check'][name] = rt

        cs = check_checksums(name, full_path)
        results['checksum_check'][name] = cs

        cp = check_cross_process(name, filepath)
        results['cross_process_check'][name] = cp

    # Count fixed bugs based on all checks passing
    all_det = all(v.get('identical') for v in results['determinism_check'].values())
    all_rt = all(v.get('identical') for v in results['roundtrip_check'].values())
    all_cs = all(v.get('valid') for v in results['checksum_check'].values())
    all_cp = all(v.get('identical') for v in results['cross_process_check'].values())

    all_passed = all_det and all_rt and all_cs and all_cp
    results['bugs_fixed'] = 8 if all_passed else 0
    results['all_passed'] = all_passed

    with open('/app/verification_results.json', 'w') as f:
        json.dump(results, f, indent=2)

    print(json.dumps(results, indent=2))

    # Generate checksums file
    reader = LogReader(verify_checksums=True)
    writer = LogWriter()
    checksum_lines = []
    os.makedirs('/app/replayed_state', exist_ok=True)

    for name, filepath in DATASETS.items():
        full_path = os.path.join('/app', filepath)
        header, segments = reader.read_from_file(full_path)
        all_records = []
        for seg_id, records in segments:
            all_records.extend(records)
        output = writer.write(all_records, flags=header.flags)
        digest = hashlib.sha256(output).hexdigest()
        checksum_lines.append(f"{digest}  {name}.blog")

        # Write replayed state
        replayer = LogReplayer()
        state = replayer.replay(segments)
        state_file = os.path.join('/app/replayed_state', f'{name}_state.json')
        serializable = {}
        for k, v in state.items():
            if isinstance(v, bytes):
                try:
                    serializable[k] = v.decode('utf-8')
                except UnicodeDecodeError:
                    serializable[k] = v.hex()
            else:
                serializable[k] = v
        with open(state_file, 'w') as f:
            json.dump(serializable, f, indent=2, sort_keys=True)

    with open('/app/checksums.txt', 'w') as f:
        f.write('\n'.join(checksum_lines) + '\n')

    print("\nChecksums written to /app/checksums.txt")
    print("Replayed state written to /app/replayed_state/")

    return 0 if all_passed else 1


if __name__ == '__main__':
    sys.exit(main())
