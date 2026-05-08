#!/bin/bash
# terminal-bench-canary DO NOT REMOVE
set -e
cd /app

cat > /app/backup_tool/backup.py << 'PYEOF'
#!/usr/bin/env python3
"""Backup tool — Python migration of backup.sh."""

import argparse
import configparser
import fnmatch
import hashlib
import json
import os
import sys
import tarfile
import time
from datetime import datetime
from pathlib import Path


def parse_size(s):
    """Parse human-readable size string (e.g. 500K, 10M, 1G) to bytes."""
    if not s:
        return None
    s = s.strip()
    if not s:
        return None
    suffix = s[-1].upper()
    if suffix in ('K', 'M', 'G'):
        try:
            num = int(s[:-1])
        except ValueError:
            print(f"Error: invalid size format '{s}'", file=sys.stderr)
            sys.exit(2)
        multipliers = {'K': 1024, 'M': 1024**2, 'G': 1024**3}
        return num * multipliers[suffix]
    else:
        try:
            return int(s)
        except ValueError:
            print(f"Error: invalid size format '{s}'", file=sys.stderr)
            sys.exit(2)


def load_excludes(path):
    """Load exclusion patterns from file."""
    patterns = []
    if not os.path.exists(path):
        return patterns
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('#'):
                continue
            patterns.append(line)
    return patterns


def should_exclude(filepath, patterns):
    """Check if a file matches any exclusion pattern."""
    basename = os.path.basename(filepath)
    for pat in patterns:
        if fnmatch.fnmatch(basename, pat):
            return True
        if fnmatch.fnmatch(filepath, pat):
            return True
    return patterns and False


def file_checksum(filepath, algo='sha256'):
    """Compute checksum of a file."""
    h = hashlib.new(algo)
    with open(filepath, 'rb') as f:
        while True:
            chunk = f.read(8192)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def load_config(config_path):
    """Load INI config file and return dict of defaults."""
    defaults = {}
    if not os.path.exists(config_path):
        return defaults
    cp = configparser.ConfigParser()
    cp.read(config_path)
    if cp.has_section('create'):
        if cp.has_option('create', 'compress'):
            defaults['create_compress'] = cp.get('create', 'compress')
        if cp.has_option('create', 'max_size'):
            defaults['create_max_size'] = cp.get('create', 'max_size')
    if cp.has_section('restore'):
        if cp.has_option('restore', 'preserve_permissions'):
            defaults['restore_preserve_permissions'] = cp.getboolean('restore', 'preserve_permissions')
    if cp.has_section('list'):
        if cp.has_option('list', 'sort_by'):
            defaults['list_sort_by'] = cp.get('list', 'sort_by')
    if cp.has_section('verify'):
        if cp.has_option('verify', 'checksum_algo'):
            defaults['verify_checksum_algo'] = cp.get('verify', 'checksum_algo')
    if cp.has_section('global'):
        if cp.has_option('global', 'verbose'):
            defaults['verbose'] = cp.getboolean('global', 'verbose')
    return defaults


class BackupTool:
    def __init__(self, verbose=False, quiet=False, log_file=None):
        self.verbose = verbose
        self.quiet = quiet
        self.log_file = log_file
        if self.log_file:
            os.makedirs(os.path.dirname(self.log_file) or '.', exist_ok=True)

    def log(self, msg):
        if not self.quiet:
            print(msg)
        if self.log_file:
            with open(self.log_file, 'a') as f:
                f.write(msg + '\n')

    def vlog(self, msg):
        if self.verbose:
            self.log(f"[VERBOSE] {msg}")

    def cmd_create(self, args, config):
        compress = args.compress if args.compress is not None else config.get('create_compress', 'gzip')
        exclude_file = args.exclude_from
        incremental = args.incremental
        dry_run = args.dry_run
        max_size_str = args.max_size
        source_dir = args.source_dir
        dest_dir = args.dest_dir
        manifest_path = args.manifest

        if not source_dir or not dest_dir:
            print("Error: create requires <source_dir> <dest_dir>", file=sys.stderr)
            sys.exit(2)

        if not os.path.isdir(source_dir):
            print(f"Error: source directory '{source_dir}' not found", file=sys.stderr)
            sys.exit(1)

        max_size = None
        if max_size_str:
            max_size = parse_size(max_size_str)
        elif config.get('create_max_size'):
            max_size = parse_size(config['create_max_size'])

        exclude_patterns = load_excludes(exclude_file)

        # Load previous manifest for incremental
        last_manifest = None
        if incremental and manifest_path and os.path.exists(manifest_path):
            with open(manifest_path) as f:
                last_manifest = json.load(f)
        elif incremental:
            # Check default manifest location
            default_manifest = os.path.join(dest_dir, 'manifest.json')
            if os.path.exists(default_manifest):
                with open(default_manifest) as f:
                    last_manifest = json.load(f)

        last_files = {}
        if last_manifest and 'files' in last_manifest:
            for entry in last_manifest['files']:
                last_files[entry['path']] = entry.get('mtime', 0)

        # Collect files
        collected = []
        for root, dirs, files in os.walk(source_dir):
            for fname in files:
                fpath = os.path.join(root, fname)
                relpath = os.path.relpath(fpath, source_dir)

                if should_exclude(relpath, exclude_patterns):
                    self.vlog(f"Excluding {relpath}")
                    continue

                stat = os.stat(fpath)
                fsize = stat.st_size

                if max_size is not None and fsize > max_size:
                    self.vlog(f"Skipping {relpath} (size {fsize} > {max_size})")
                    continue

                if incremental and relpath in last_files:
                    if stat.st_mtime <= last_files[relpath]:
                        self.vlog(f"Skipping unchanged {relpath}")
                        continue

                collected.append((fpath, relpath, fsize, stat.st_mtime))

        self.log(f"Creating backup of {source_dir} to {dest_dir} (compress: {compress})")

        if dry_run:
            self.log(f"[DRY-RUN] Would backup {source_dir}")
            for _, relpath, _, _ in collected:
                self.log(f"  {relpath}")
            return

        os.makedirs(dest_dir, exist_ok=True)
        timestamp_str = datetime.now().strftime('%Y%m%d_%H%M%S')

        ext_map = {'none': '.tar', 'gzip': '.tar.gz', 'bz2': '.tar.bz2', 'xz': '.tar.xz'}
        mode_map = {'none': 'w', 'gzip': 'w:gz', 'bz2': 'w:bz2', 'xz': 'w:xz'}

        if compress not in ext_map:
            print(f"Error: invalid compression: {compress}", file=sys.stderr)
            sys.exit(2)

        archive_name = f"backup_{timestamp_str}{ext_map[compress]}"
        archive_path = os.path.join(dest_dir, archive_name)

        total_size = 0
        file_entries = []

        with tarfile.open(archive_path, mode_map[compress]) as tf:
            for fpath, relpath, fsize, mtime in collected:
                tf.add(fpath, arcname=relpath)
                checksum = file_checksum(fpath, 'sha256')
                total_size += fsize
                file_entries.append({
                    'path': relpath,
                    'size': fsize,
                    'mtime': mtime,
                    'checksum': checksum
                })

        # Write manifest
        if not manifest_path:
            manifest_path = os.path.join(dest_dir, 'manifest.json')

        manifest = {
            'timestamp': datetime.now().isoformat(),
            'source_dir': source_dir,
            'file_count': len(file_entries),
            'total_size_bytes': total_size,
            'compression': compress,
            'files': file_entries
        }

        with open(manifest_path, 'w') as f:
            json.dump(manifest, f, indent=2)

        self.log("Backup created successfully")

    def cmd_restore(self, args, config):
        backup_file = args.backup_file
        dest_dir = args.dest_dir
        force = args.force
        preserve_perms = args.preserve_permissions
        strip = args.strip_components

        if not backup_file or not dest_dir:
            print("Error: restore requires <backup_file> <dest_dir>", file=sys.stderr)
            sys.exit(2)

        if not os.path.exists(backup_file):
            print(f"Error: backup file '{backup_file}' not found", file=sys.stderr)
            sys.exit(1)

        os.makedirs(dest_dir, exist_ok=True)

        # Determine compression from extension
        if backup_file.endswith('.tar.gz') or backup_file.endswith('.tgz'):
            mode = 'r:gz'
        elif backup_file.endswith('.tar.bz2'):
            mode = 'r:bz2'
        elif backup_file.endswith('.tar.xz'):
            mode = 'r:xz'
        else:
            mode = 'r'

        with tarfile.open(backup_file, mode) as tf:
            members = tf.getmembers()

            if strip > 0:
                new_members = []
                for m in members:
                    parts = m.name.split('/')
                    if len(parts) > strip:
                        m.name = '/'.join(parts[strip:])
                        new_members.append(m)
                    elif m.isdir():
                        continue
                members = new_members

            if not force:
                for m in members:
                    target = os.path.join(dest_dir, m.name)
                    if os.path.exists(target) and not m.isdir():
                        self.vlog(f"Skipping existing {m.name}")

            for m in members:
                target = os.path.join(dest_dir, m.name)
                if not force and os.path.exists(target) and not m.isdir():
                    continue
                tf.extract(m, dest_dir)

                if not preserve_perms and not m.isdir():
                    try:
                        os.chmod(target, 0o644)
                    except OSError:
                        pass

        self.log(f"Restored to {dest_dir}")

    def cmd_list(self, args, config):
        backup_dir = args.backup_dir
        long_fmt = args.long
        sort_by = args.sort_by if args.sort_by else config.get('list_sort_by', 'name')

        if not backup_dir:
            print("Error: list requires <backup_dir>", file=sys.stderr)
            sys.exit(2)

        if not os.path.isdir(backup_dir):
            print(f"Error: directory '{backup_dir}' not found", file=sys.stderr)
            sys.exit(1)

        import glob
        pattern = os.path.join(backup_dir, 'backup_*.tar*')
        files = glob.glob(pattern)

        if not files:
            return

        # Collect file info
        file_info = []
        for f in files:
            stat = os.stat(f)
            file_info.append({
                'path': f,
                'name': os.path.basename(f),
                'size': stat.st_size,
                'mtime': stat.st_mtime,
                'date': datetime.fromtimestamp(stat.st_mtime).strftime('%Y-%m-%d %H:%M:%S')
            })

        # Sort
        if sort_by == 'name':
            file_info.sort(key=lambda x: x['name'])
        elif sort_by == 'date':
            file_info.sort(key=lambda x: x['mtime'])
        elif sort_by == 'size':
            file_info.sort(key=lambda x: x['size'])

        for fi in file_info:
            if long_fmt:
                size_str = self._human_size(fi['size'])
                print(f"{fi['date']}  {size_str:>8s}  {fi['path']}")
            else:
                print(fi['path'])

    def cmd_verify(self, args, config):
        backup_file = args.backup_file
        algo = args.checksum_algo if args.checksum_algo else config.get('verify_checksum_algo', 'sha256')

        if not backup_file:
            print("Error: verify requires <backup_file>", file=sys.stderr)
            sys.exit(2)

        if not os.path.exists(backup_file):
            print(f"Error: backup file '{backup_file}' not found", file=sys.stderr)
            sys.exit(1)

        checksum = file_checksum(backup_file, algo)
        print(checksum)
        self.log("Verification complete")

    @staticmethod
    def _human_size(nbytes):
        for unit in ('B', 'K', 'M', 'G', 'T'):
            if nbytes < 1024:
                return f"{nbytes:.0f}{unit}" if unit == 'B' else f"{nbytes:.1f}{unit}"
            nbytes /= 1024
        return f"{nbytes:.1f}P"


def main():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    default_config = os.path.join(script_dir, 'backup.conf')
    default_exclude = os.path.join(script_dir, 'excludes.conf')

    # Pre-scan for --config to load config first
    config_path = default_config
    for i, arg in enumerate(sys.argv[1:]):
        if arg == '--config' and i + 2 < len(sys.argv):
            config_path = sys.argv[i + 2]
            break

    config = load_config(config_path)

    parser = argparse.ArgumentParser(
        prog='backup.py',
        description='Backup tool — Python migration of backup.sh'
    )
    parser.add_argument('-v', '--verbose', action='store_true', default=False)
    parser.add_argument('-q', '--quiet', action='store_true', default=False)
    parser.add_argument('--log-file', default=None)
    parser.add_argument('--config', default=default_config)

    subparsers = parser.add_subparsers(dest='command')

    # create
    create_p = subparsers.add_parser('create')
    create_p.add_argument('-c', '--compress', choices=['none', 'gzip', 'bz2', 'xz'], default=None)
    create_p.add_argument('-e', '--exclude-from', default=default_exclude)
    create_p.add_argument('-i', '--incremental', action='store_true', default=False)
    create_p.add_argument('-m', '--manifest', default=None)
    create_p.add_argument('-n', '--dry-run', action='store_true', default=False)
    create_p.add_argument('--max-size', default=None)
    create_p.add_argument('source_dir')
    create_p.add_argument('dest_dir')

    # restore
    restore_p = subparsers.add_parser('restore')
    restore_p.add_argument('-f', '--force', action='store_true', default=False)
    restore_p.add_argument('-p', '--preserve-permissions', action='store_true', default=False)
    restore_p.add_argument('--strip-components', type=int, default=0)
    restore_p.add_argument('backup_file')
    restore_p.add_argument('dest_dir')

    # list
    list_p = subparsers.add_parser('list')
    list_p.add_argument('-l', '--long', action='store_true', default=False)
    list_p.add_argument('--sort-by', choices=['name', 'date', 'size'], default=None)
    list_p.add_argument('backup_dir')

    # verify
    verify_p = subparsers.add_parser('verify')
    verify_p.add_argument('--checksum-algo', choices=['md5', 'sha1', 'sha256'], default=None)
    verify_p.add_argument('backup_file')

    if len(sys.argv) < 2:
        parser.print_help(sys.stderr)
        sys.exit(2)

    args = parser.parse_args()

    if args.verbose and args.quiet:
        print("Error: --verbose and --quiet are mutually exclusive", file=sys.stderr)
        sys.exit(2)

    tool = BackupTool(verbose=args.verbose, quiet=args.quiet, log_file=args.log_file)

    if not args.command:
        parser.print_help(sys.stderr)
        sys.exit(2)

    if args.command == 'create':
        tool.cmd_create(args, config)
    elif args.command == 'restore':
        tool.cmd_restore(args, config)
    elif args.command == 'list':
        tool.cmd_list(args, config)
    elif args.command == 'verify':
        tool.cmd_verify(args, config)


if __name__ == '__main__':
    main()
PYEOF

chmod +x /app/backup_tool/backup.py
