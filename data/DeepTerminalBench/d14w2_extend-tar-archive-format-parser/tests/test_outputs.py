#!/usr/bin/env python3
"""Tests for the tar archive parser extension task."""
import json
import os
import subprocess

PARSER = "/app/tar/target/release/parser"
CORPUS = "/app/tar/corpus"


def build_parser():
    """Build the Rust parser."""
    subprocess.run(
        ["cargo", "build", "--release"],
        cwd="/app/tar",
        capture_output=True, timeout=120
    )


def run_parser(filename):
    """Run the parser on a corpus file and return (exit_code, parsed_json)."""
    filepath = os.path.join(CORPUS, filename)
    build_parser()
    result = subprocess.run(
        [PARSER, filepath],
        capture_output=True, text=True, timeout=30
    )
    try:
        data = json.loads(result.stdout)
    except (json.JSONDecodeError, ValueError):
        data = None
    return result.returncode, data


# ── Build ─────────────────────────────────────────────────

def test_builds():
    result = subprocess.run(
        ["cargo", "build", "--release"],
        cwd="/app/tar",
        capture_output=True, text=True, timeout=120
    )
    assert result.returncode == 0, f"Build failed: {result.stderr}"
    assert os.path.exists(PARSER)


# ── Single File ───────────────────────────────────────────

def test_single_file_valid_json():
    code, data = run_parser("single_file.tar")
    assert code == 0
    assert isinstance(data, dict)
    assert "entries" in data

def test_single_file_entry():
    code, data = run_parser("single_file.tar")
    assert code == 0
    assert len(data["entries"]) == 1
    e = data["entries"][0]
    assert e["name"] == "hello.txt"
    assert e["type"] == "regular"
    assert e["size"] == 13
    assert e["mode"] == 0o644
    assert e["uid"] == 1000
    assert e["gid"] == 1000
    assert e["uname"] == "alice"
    assert e["gname"] == "users"
    assert e["mtime"] == 1700000000


# ── Multiple Files ────────────────────────────────────────

def test_multi_file_count():
    code, data = run_parser("multi_file.tar")
    assert code == 0
    assert len(data["entries"]) == 3

def test_multi_file_names():
    code, data = run_parser("multi_file.tar")
    assert code == 0
    names = [e["name"] for e in data["entries"]]
    assert names == ["file_a.txt", "file_b.txt", "file_c.dat"]

def test_multi_file_sizes():
    code, data = run_parser("multi_file.tar")
    assert code == 0
    sizes = [e["size"] for e in data["entries"]]
    assert sizes == [13, 17, 6]


# ── Directory ─────────────────────────────────────────────

def test_directory_type():
    code, data = run_parser("directory.tar")
    assert code == 0
    assert len(data["entries"]) == 2
    assert data["entries"][0]["type"] == "directory"
    assert data["entries"][0]["name"] in ("mydir/", "mydir")

def test_directory_file_inside():
    code, data = run_parser("directory.tar")
    assert code == 0
    assert data["entries"][1]["name"] == "mydir/data.txt"
    assert data["entries"][1]["type"] == "regular"
    assert data["entries"][1]["size"] == 9


# ── Symlink ───────────────────────────────────────────────

def test_symlink_type():
    code, data = run_parser("symlink.tar")
    assert code == 0
    assert len(data["entries"]) == 2
    link = data["entries"][1]
    assert link["type"] == "symlink"
    assert link["name"] == "link.txt"
    assert link["linkname"] == "target.txt"


# ── Hardlink ──────────────────────────────────────────────

def test_hardlink_type():
    code, data = run_parser("hardlink.tar")
    assert code == 0
    assert len(data["entries"]) == 2
    hl = data["entries"][1]
    assert hl["type"] == "hardlink"
    assert hl["name"] == "hardcopy.dat"
    assert hl["linkname"] == "original.dat"


# ── GNU Long Name ─────────────────────────────────────────

def test_long_name():
    code, data = run_parser("long_name.tar")
    assert code == 0
    assert len(data["entries"]) == 1
    expected = "very/deep/nested/directory/structure/that/goes/on/and/on/to/exceed/one/hundred/characters/in/total/filename.txt"
    assert data["entries"][0]["name"] == expected


# ── UStar Prefix ──────────────────────────────────────────

def test_ustar_prefix():
    code, data = run_parser("ustar_prefix.tar")
    assert code == 0
    assert len(data["entries"]) == 1
    expected = "a" * 60 + "/" + "b" * 30 + "/short.txt"
    assert data["entries"][0]["name"] == expected
    assert data["entries"][0]["size"] == 3


# ── Permissions ───────────────────────────────────────────

def test_permissions_mode():
    code, data = run_parser("permissions.tar")
    assert code == 0
    assert len(data["entries"]) == 4
    assert data["entries"][0]["mode"] == 0o444
    assert data["entries"][1]["mode"] == 0o755
    assert data["entries"][2]["mode"] == 0o4755
    assert data["entries"][3]["mode"] == 0o1777

def test_permissions_types():
    code, data = run_parser("permissions.tar")
    assert code == 0
    types = [e["type"] for e in data["entries"]]
    assert types == ["regular", "regular", "regular", "directory"]


# ── Empty File ────────────────────────────────────────────

def test_empty_file():
    code, data = run_parser("empty_file.tar")
    assert code == 0
    assert len(data["entries"]) == 1
    assert data["entries"][0]["size"] == 0
    assert data["entries"][0]["name"] == "empty.txt"


# ── Mixed Types ───────────────────────────────────────────

def test_mixed_types():
    code, data = run_parser("mixed.tar")
    assert code == 0
    assert len(data["entries"]) == 3
    types = [e["type"] for e in data["entries"]]
    assert types == ["directory", "regular", "symlink"]

def test_mixed_symlink_target():
    code, data = run_parser("mixed.tar")
    assert code == 0
    sym = data["entries"][2]
    assert sym["linkname"] == "main.rs"


# ── Username/Groupname ────────────────────────────────────

def test_uname_gname():
    code, data = run_parser("single_file.tar")
    assert code == 0
    e = data["entries"][0]
    assert e["uname"] == "alice"
    assert e["gname"] == "users"

def test_large_uid():
    code, data = run_parser("large_uid.tar")
    assert code == 0
    e = data["entries"][0]
    assert e["uid"] == 65534
    assert e["gid"] == 65534
    assert e["uname"] == "nobody"
    assert e["gname"] == "nogroup"


# ── Checksum Validation ──────────────────────────────────

def test_checksum_valid():
    code, data = run_parser("single_file.tar")
    assert code == 0
    assert data["entries"][0]["checksum_valid"] is True

def test_checksum_invalid():
    code, data = run_parser("bad_checksum.tar")
    assert code == 0
    assert len(data["entries"]) == 1
    assert data["entries"][0]["checksum_valid"] is False


# ── Empty Archive ─────────────────────────────────────────

def test_empty_archive():
    code, data = run_parser("empty_archive.tar")
    assert code == 0
    assert len(data["entries"]) == 0


# ── Error Handling ────────────────────────────────────────

def test_bad_archive():
    code, data = run_parser("bad_archive.tar")
    assert code == 1
    assert isinstance(data, dict)
    assert "error" in data

def test_valid_json_on_error():
    code, data = run_parser("bad_archive.tar")
    assert code == 1
    assert data is not None
    assert isinstance(data, dict)
