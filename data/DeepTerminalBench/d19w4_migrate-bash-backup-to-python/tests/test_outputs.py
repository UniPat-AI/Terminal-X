#!/usr/bin/env python3
# terminal-bench-canary DO NOT REMOVE
"""Tests for backup tool migration from Bash to Python."""

import hashlib
import json
import os
import shutil
import subprocess
import tarfile
import tempfile
import time

import pytest

BACKUP_PY = "/app/backup_tool/backup.py"
TESTDATA = "/app/backup_tool/testdata"
EXCLUDES = "/app/backup_tool/excludes.conf"
CONFIG = "/app/backup_tool/backup.conf"


def run_backup(*args, expect_fail=False):
    """Run backup.py with given args."""
    cmd = ["python3", BACKUP_PY] + list(args)
    result = subprocess.run(cmd, capture_output=True, text=True)
    if not expect_fail:
        assert result.returncode == 0, (
            f"Command failed: {' '.join(cmd)}\nstdout: {result.stdout}\nstderr: {result.stderr}"
        )
    return result


# ── r1: backup.py exists and is executable via python3 ──

class TestBackupPyExists:
    def test_file_exists(self):
        assert os.path.exists(BACKUP_PY), "backup.py must exist"

    def test_runs_with_python3(self):
        result = subprocess.run(
            ["python3", BACKUP_PY], capture_output=True, text=True
        )
        # Should print help and exit 2 (no command given)
        assert result.returncode == 2


# ── r3: create subcommand produces a tar archive ──

class TestCreateBasic:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_create_produces_archive(self):
        result = run_backup("create", "-e", "/dev/null", TESTDATA, self.dest)
        archives = [f for f in os.listdir(self.dest) if f.startswith("backup_") and ".tar" in f]
        assert len(archives) >= 1, "create must produce a tar archive"

    def test_create_missing_args_exit_2(self):
        result = run_backup("create", expect_fail=True)
        assert result.returncode == 2


# ── r4: --compress gzip creates .tar.gz ──

class TestCompressGzip:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_gzip_extension(self):
        run_backup("create", "-c", "gzip", "-e", "/dev/null", TESTDATA, self.dest)
        files = os.listdir(self.dest)
        gz_files = [f for f in files if f.endswith(".tar.gz")]
        assert len(gz_files) >= 1, "gzip compression must produce .tar.gz"


# ── r5: --compress none creates plain .tar ──

class TestCompressNone:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_none_extension(self):
        run_backup("create", "-c", "none", "-e", "/dev/null", TESTDATA, self.dest)
        files = os.listdir(self.dest)
        tar_files = [f for f in files if f.endswith(".tar") and ".tar." not in f]
        assert len(tar_files) >= 1, "none compression must produce plain .tar"


# ── r6: --exclude-from filters files matching glob patterns ──

class TestExcludeFrom:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()
        self.excl = tempfile.NamedTemporaryFile(mode='w', suffix='.conf', delete=False)
        self.excl.write("*.tmp\n")
        self.excl.close()

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)
        os.unlink(self.excl.name)

    def test_exclude_tmp_files(self):
        run_backup("create", "-e", self.excl.name, "-m", os.path.join(self.dest, "manifest.json"),
                    TESTDATA, self.dest)
        manifest_path = os.path.join(self.dest, "manifest.json")
        assert os.path.exists(manifest_path)
        with open(manifest_path) as f:
            manifest = json.load(f)
        file_paths = [entry['path'] for entry in manifest['files']]
        tmp_files = [p for p in file_paths if p.endswith('.tmp')]
        assert len(tmp_files) == 0, "*.tmp files should be excluded"


# ── r7: --incremental only backs up files newer than last manifest ──

class TestIncremental:
    def setup_method(self):
        self.src = tempfile.mkdtemp()
        self.dest = tempfile.mkdtemp()
        # Create initial files
        with open(os.path.join(self.src, "old.txt"), 'w') as f:
            f.write("old content")

    def teardown_method(self):
        shutil.rmtree(self.src, ignore_errors=True)
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_incremental_skips_unchanged(self):
        # First backup
        manifest_path = os.path.join(self.dest, "manifest.json")
        run_backup("create", "-e", "/dev/null", "-m", manifest_path, self.src, self.dest)

        # Add new file after a short delay
        time.sleep(1.1)
        with open(os.path.join(self.src, "new.txt"), 'w') as f:
            f.write("new content")

        # Clear old archives
        for f in os.listdir(self.dest):
            if f.startswith("backup_"):
                os.remove(os.path.join(self.dest, f))

        # Incremental backup
        run_backup("create", "-e", "/dev/null", "-i", "-m", manifest_path, self.src, self.dest)

        with open(manifest_path) as f:
            manifest = json.load(f)
        file_paths = [entry['path'] for entry in manifest['files']]
        assert "new.txt" in file_paths, "New file should be included"
        assert "old.txt" not in file_paths, "Unchanged file should be skipped in incremental"


# ── r8: Manifest JSON has correct schema ──

class TestManifestSchema:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_manifest_fields(self):
        manifest_path = os.path.join(self.dest, "manifest.json")
        run_backup("create", "-e", "/dev/null", "-m", manifest_path, TESTDATA, self.dest)
        assert os.path.exists(manifest_path)
        with open(manifest_path) as f:
            m = json.load(f)
        for key in ('timestamp', 'source_dir', 'file_count', 'total_size_bytes', 'compression', 'files'):
            assert key in m, f"Manifest missing key: {key}"
        assert isinstance(m['files'], list)
        assert m['file_count'] == len(m['files'])
        if m['files']:
            entry = m['files'][0]
            for k in ('path', 'size', 'mtime', 'checksum'):
                assert k in entry, f"File entry missing key: {k}"


# ── r9: --max-size parses human-readable sizes correctly ──

class TestMaxSizeParsing:
    def setup_method(self):
        self.src = tempfile.mkdtemp()
        self.dest = tempfile.mkdtemp()
        # Create a file that is about 2KB
        with open(os.path.join(self.src, "small.txt"), 'w') as f:
            f.write("x" * 100)
        # Create a larger file (~5KB)
        with open(os.path.join(self.src, "large.txt"), 'w') as f:
            f.write("y" * 5000)

    def teardown_method(self):
        shutil.rmtree(self.src, ignore_errors=True)
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_max_size_filters_large_files(self):
        manifest_path = os.path.join(self.dest, "manifest.json")
        # 1K = 1024 bytes; large.txt is ~5000 bytes > 1K
        run_backup("create", "-e", "/dev/null", "--max-size", "1K",
                    "-m", manifest_path, self.src, self.dest)
        with open(manifest_path) as f:
            m = json.load(f)
        file_paths = [e['path'] for e in m['files']]
        assert "small.txt" in file_paths, "small.txt should be included (100 bytes < 1K)"
        assert "large.txt" not in file_paths, "large.txt should be excluded (5000 bytes > 1K)"


# ── r10: --max-size rejects invalid formats ──

class TestMaxSizeInvalid:
    def test_invalid_size_format_exit_2(self):
        result = run_backup("create", "--max-size", "10X", "-e", "/dev/null",
                            TESTDATA, "/tmp/test_invalid", expect_fail=True)
        assert result.returncode == 2, "Invalid size format must exit with code 2"

    def test_invalid_size_abc(self):
        result = run_backup("create", "--max-size", "abc", "-e", "/dev/null",
                            TESTDATA, "/tmp/test_invalid2", expect_fail=True)
        assert result.returncode == 2


# ── r11: restore extracts backup to destination ──

class TestRestore:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()
        self.restore_dir = tempfile.mkdtemp()
        run_backup("create", "-c", "gzip", "-e", "/dev/null", TESTDATA, self.dest)
        archives = [f for f in os.listdir(self.dest) if f.startswith("backup_") and ".tar" in f]
        self.archive = os.path.join(self.dest, archives[0])

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)
        shutil.rmtree(self.restore_dir, ignore_errors=True)

    def test_restore_extracts_files(self):
        run_backup("restore", self.archive, self.restore_dir)
        restored_files = []
        for root, dirs, files in os.walk(self.restore_dir):
            for f in files:
                restored_files.append(os.path.relpath(os.path.join(root, f), self.restore_dir))
        assert len(restored_files) > 0, "Restore should extract files"


# ── r12: restore --force overwrites existing files ──

class TestRestoreForce:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()
        self.restore_dir = tempfile.mkdtemp()
        run_backup("create", "-c", "gzip", "-e", "/dev/null", TESTDATA, self.dest)
        archives = [f for f in os.listdir(self.dest) if f.startswith("backup_") and ".tar" in f]
        self.archive = os.path.join(self.dest, archives[0])
        # Pre-create a file that would conflict
        os.makedirs(os.path.join(self.restore_dir, "subdir"), exist_ok=True)
        with open(os.path.join(self.restore_dir, "file1.txt"), 'w') as f:
            f.write("should be overwritten")

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)
        shutil.rmtree(self.restore_dir, ignore_errors=True)

    def test_force_overwrites(self):
        run_backup("restore", "--force", self.archive, self.restore_dir)
        with open(os.path.join(self.restore_dir, "file1.txt")) as f:
            content = f.read()
        assert "should be overwritten" not in content, "--force should overwrite existing files"


# ── r13: list shows available backups ──

class TestList:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()
        run_backup("create", "-c", "gzip", "-e", "/dev/null", TESTDATA, self.dest)

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_list_shows_backups(self):
        result = run_backup("list", self.dest)
        assert "backup_" in result.stdout, "list should show backup files"


# ── r14: list --long shows detailed info ──

class TestListLong:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()
        run_backup("create", "-c", "gzip", "-e", "/dev/null", TESTDATA, self.dest)

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_long_format(self):
        result = run_backup("list", "-l", self.dest)
        # Long format should contain date-like pattern and size
        assert "backup_" in result.stdout
        # Should have more detail than plain listing
        lines = result.stdout.strip().split('\n')
        assert len(lines) >= 1
        # Each line in long format has date, size, path
        for line in lines:
            parts = line.split()
            assert len(parts) >= 3, f"Long format line should have date/size/path: {line}"


# ── r15: verify validates backup integrity ──

class TestVerify:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()
        run_backup("create", "-c", "gzip", "-e", "/dev/null", TESTDATA, self.dest)
        archives = [f for f in os.listdir(self.dest) if f.startswith("backup_") and ".tar" in f]
        self.archive = os.path.join(self.dest, archives[0])

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_verify_produces_checksum(self):
        result = run_backup("verify", self.archive)
        # Default is sha256 - should be 64 hex characters
        checksum_line = result.stdout.strip().split('\n')[0]
        assert len(checksum_line) == 64, f"sha256 checksum should be 64 chars, got: {checksum_line}"

    def test_verify_md5(self):
        result = run_backup("verify", "--checksum-algo", "md5", self.archive)
        checksum_line = result.stdout.strip().split('\n')[0]
        assert len(checksum_line) == 32, f"md5 checksum should be 32 chars, got: {checksum_line}"

    def test_verify_sha1(self):
        result = run_backup("verify", "--checksum-algo", "sha1", self.archive)
        checksum_line = result.stdout.strip().split('\n')[0]
        assert len(checksum_line) == 40, f"sha1 checksum should be 40 chars, got: {checksum_line}"


# ── r16: --verbose and --quiet mutually exclusive ──

class TestVerboseQuiet:
    def test_verbose_quiet_conflict(self):
        result = run_backup("-v", "-q", "list", "/tmp", expect_fail=True)
        assert result.returncode == 2, "Using -v and -q together must exit 2"
        assert "mutually exclusive" in result.stderr.lower()


# ── r17: Config file defaults and CLI override ──

class TestConfigDefaults:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()
        # Config says compress=gzip; we override with --compress none
        self.alt_config = tempfile.NamedTemporaryFile(mode='w', suffix='.conf', delete=False)
        self.alt_config.write("[create]\ncompress = bz2\n")
        self.alt_config.close()

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)
        os.unlink(self.alt_config.name)

    def test_config_default_used(self):
        """Config default compress=bz2 should be used when no CLI arg."""
        run_backup("--config", self.alt_config.name, "create", "-e", "/dev/null",
                    TESTDATA, self.dest)
        files = os.listdir(self.dest)
        bz2_files = [f for f in files if f.endswith(".tar.bz2")]
        assert len(bz2_files) >= 1, "Config default compress=bz2 should produce .tar.bz2"

    def test_cli_overrides_config(self):
        """CLI --compress none should override config default."""
        run_backup("--config", self.alt_config.name, "create", "-c", "none", "-e", "/dev/null",
                    TESTDATA, self.dest)
        files = os.listdir(self.dest)
        tar_files = [f for f in files if f.endswith(".tar") and ".tar." not in f]
        assert len(tar_files) >= 1, "CLI --compress none should override config"


# ── r18: Exit codes ──

class TestExitCodes:
    def test_no_args_exit_2(self):
        result = subprocess.run(["python3", BACKUP_PY], capture_output=True, text=True)
        assert result.returncode == 2

    def test_unknown_command_exit_2(self):
        result = subprocess.run(
            ["python3", BACKUP_PY, "bogus"], capture_output=True, text=True
        )
        assert result.returncode == 2

    def test_success_exit_0(self):
        dest = tempfile.mkdtemp()
        try:
            result = subprocess.run(
                ["python3", BACKUP_PY, "create", "-e", "/dev/null", TESTDATA, dest],
                capture_output=True, text=True
            )
            assert result.returncode == 0
        finally:
            shutil.rmtree(dest, ignore_errors=True)


# ── r19: --dry-run ──

class TestDryRun:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_dry_run_no_archive(self):
        result = run_backup("create", "-n", "-e", "/dev/null", TESTDATA, self.dest)
        archives = [f for f in os.listdir(self.dest) if f.startswith("backup_")]
        assert len(archives) == 0, "Dry run should not create archives"
        assert "DRY-RUN" in result.stdout


# ── r20: list --sort-by ──

class TestListSortBy:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()
        # Create two backups with different compressions
        run_backup("create", "-c", "gzip", "-e", "/dev/null", TESTDATA, self.dest)
        time.sleep(1.1)
        run_backup("create", "-c", "none", "-e", "/dev/null", TESTDATA, self.dest)

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_sort_by_name(self):
        result = run_backup("list", "--sort-by", "name", self.dest)
        lines = [l.strip() for l in result.stdout.strip().split('\n') if l.strip()]
        assert len(lines) >= 2
        names = [os.path.basename(l) for l in lines]
        assert names == sorted(names), "sort-by name should produce alphabetical order"

    def test_sort_by_size(self):
        result = run_backup("list", "--sort-by", "size", self.dest)
        lines = [l.strip() for l in result.stdout.strip().split('\n') if l.strip()]
        assert len(lines) >= 2


# ── Compression variants: bz2 and xz ──

class TestCompressionVariants:
    def setup_method(self):
        self.dest = tempfile.mkdtemp()

    def teardown_method(self):
        shutil.rmtree(self.dest, ignore_errors=True)

    def test_bz2(self):
        run_backup("create", "-c", "bz2", "-e", "/dev/null", TESTDATA, self.dest)
        files = os.listdir(self.dest)
        bz2_files = [f for f in files if f.endswith(".tar.bz2")]
        assert len(bz2_files) >= 1

    def test_xz(self):
        run_backup("create", "-c", "xz", "-e", "/dev/null", TESTDATA, self.dest)
        files = os.listdir(self.dest)
        xz_files = [f for f in files if f.endswith(".tar.xz")]
        assert len(xz_files) >= 1
