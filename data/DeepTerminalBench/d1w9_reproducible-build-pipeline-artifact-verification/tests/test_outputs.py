import json
import os
import subprocess
import hashlib
import tarfile
import sys
import time
import shutil

results = {}


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8192), b""):
            h.update(chunk)
    return h.hexdigest()


def test_reprobuild_exists():
    """reprobuild.py exists at /app/reprobuild.py"""
    try:
        assert os.path.isfile("/app/reprobuild.py"), "reprobuild.py not found"
        # Check it's valid Python
        result = subprocess.run(
            ["python3", "-c", "import ast; ast.parse(open('/app/reprobuild.py').read())"],
            capture_output=True, text=True
        )
        assert result.returncode == 0, f"reprobuild.py is not valid Python: {result.stderr}"
        results["test_reprobuild_exists"] = True
    except Exception as e:
        results["test_reprobuild_exists"] = False
        print(f"FAIL test_reprobuild_exists: {e}")


def test_build_artifacts_exist():
    """Build produces all expected artifacts: .o files, .a files, executable"""
    try:
        expected_objects = [
            "build/src/math/add.o",
            "build/src/math/multiply.o",
            "build/src/math/power.o",
            "build/src/utils/string_helpers.o",
            "build/src/utils/memory_pool.o",
            "build/src/main.o",
        ]
        for obj in expected_objects:
            path = os.path.join("/app", obj)
            assert os.path.isfile(path), f"Missing object file: {obj}"

        assert os.path.isfile("/app/build/libmath.a"), "Missing libmath.a"
        assert os.path.isfile("/app/build/libutils.a"), "Missing libutils.a"
        assert os.path.isfile("/app/build/main_app"), "Missing main_app executable"
        results["test_build_artifacts_exist"] = True
    except Exception as e:
        results["test_build_artifacts_exist"] = False
        print(f"FAIL test_build_artifacts_exist: {e}")


def test_executable_runs():
    """The built executable runs and produces output"""
    try:
        result = subprocess.run(
            ["/app/build/main_app"], capture_output=True, text=True, timeout=10
        )
        assert result.returncode == 0, f"main_app exited with {result.returncode}"
        assert "MathUtils" in result.stdout, "Expected 'MathUtils' in output"
        assert "add(3, 4) = 7" in result.stdout, "Expected correct add result"
        assert "multiply(5, 6) = 30" in result.stdout, "Expected correct multiply result"
        results["test_executable_runs"] = True
    except Exception as e:
        results["test_executable_runs"] = False
        print(f"FAIL test_executable_runs: {e}")


def test_date_time_override():
    """__DATE__ and __TIME__ are overridden with fixed values"""
    try:
        result = subprocess.run(
            ["/app/build/main_app"], capture_output=True, text=True, timeout=10
        )
        assert result.returncode == 0
        # Should contain the fixed date, not current date
        assert "Jan 01 2024" in result.stdout or "Jan  1 2024" in result.stdout, \
            "Expected fixed date in output, not current date"
        assert "00:00:00" in result.stdout, "Expected fixed time 00:00:00 in output"
        results["test_date_time_override"] = True
    except Exception as e:
        results["test_date_time_override"] = False
        print(f"FAIL test_date_time_override: {e}")


def test_cache_directory_exists():
    """Content-addressable cache directory exists with correct structure"""
    try:
        cache_dir = "/app/build/.cache"
        assert os.path.isdir(cache_dir), "Cache directory not found"
        # Check there are subdirectories with 8-char hex prefixes
        entries = os.listdir(cache_dir)
        assert len(entries) > 0, "Cache directory is empty"
        for entry in entries:
            assert len(entry) == 8, f"Cache prefix '{entry}' is not 8 chars"
            int(entry, 16)  # Must be valid hex
        results["test_cache_directory_exists"] = True
    except Exception as e:
        results["test_cache_directory_exists"] = False
        print(f"FAIL test_cache_directory_exists: {e}")


def test_deps_json_exists():
    """Dependency database .deps.json exists with correct structure"""
    try:
        deps_path = "/app/build/.deps.json"
        assert os.path.isfile(deps_path), ".deps.json not found"
        with open(deps_path) as f:
            deps = json.load(f)
        assert isinstance(deps, dict), ".deps.json must be a JSON object"
        # Should have entries for each .o file
        assert len(deps) >= 6, f"Expected at least 6 entries, got {len(deps)}"
        # Check structure of at least one entry
        for key, val in deps.items():
            assert "source_hash" in val or "source_sha256" in val or "inputs" in val or "hash" in val, \
                f"Entry {key} missing hash information"
            break
        results["test_deps_json_exists"] = True
    except Exception as e:
        results["test_deps_json_exists"] = False
        print(f"FAIL test_deps_json_exists: {e}")


def test_deps_json_has_header_deps():
    """Dependency database includes header dependencies"""
    try:
        with open("/app/build/.deps.json") as f:
            deps = json.load(f)
        # Find an entry that should have header dependencies
        # add.c includes math/ops.h which includes math/constants.h
        found_header_dep = False
        for key, val in deps.items():
            val_str = json.dumps(val)
            if "ops.h" in val_str or "constants.h" in val_str or "helpers.h" in val_str:
                found_header_dep = True
                break
        assert found_header_dep, "No header dependencies found in .deps.json"
        results["test_deps_json_has_header_deps"] = True
    except Exception as e:
        results["test_deps_json_has_header_deps"] = False
        print(f"FAIL test_deps_json_has_header_deps: {e}")


def test_manifest_exists_and_valid():
    """manifest.json exists and is valid JSON with required fields"""
    try:
        path = "/app/manifest.json"
        assert os.path.isfile(path), "manifest.json not found"
        with open(path) as f:
            manifest = json.load(f)
        required_keys = ["project", "build_id", "timestamp", "environment", "targets", "dependency_graph"]
        for key in required_keys:
            assert key in manifest, f"Missing required field: {key}"
        assert manifest["project"]["name"] == "mathutils", "Wrong project name"
        assert manifest["project"]["version"] == "1.2.0", "Wrong project version"
        results["test_manifest_exists_and_valid"] = True
    except Exception as e:
        results["test_manifest_exists_and_valid"] = False
        print(f"FAIL test_manifest_exists_and_valid: {e}")


def test_manifest_environment():
    """Manifest environment section has compiler version info"""
    try:
        with open("/app/manifest.json") as f:
            manifest = json.load(f)
        env = manifest["environment"]
        assert "cc" in env, "Missing cc field"
        assert "cc_version" in env, "Missing cc_version field"
        assert "ar" in env, "Missing ar field"
        assert "os" in env, "Missing os field"
        assert "arch" in env, "Missing arch field"
        assert env["cc"] == "gcc", "Expected gcc as compiler"
        assert len(env["cc_version"]) > 0, "cc_version is empty"
        results["test_manifest_environment"] = True
    except Exception as e:
        results["test_manifest_environment"] = False
        print(f"FAIL test_manifest_environment: {e}")


def test_manifest_targets():
    """Manifest targets section has all targets with correct structure"""
    try:
        with open("/app/manifest.json") as f:
            manifest = json.load(f)
        targets = manifest["targets"]
        for name in ["libmath", "libutils", "main_app"]:
            assert name in targets, f"Missing target: {name}"
            t = targets[name]
            assert "type" in t, f"Target {name} missing 'type'"
            assert "output" in t, f"Target {name} missing 'output'"
            assert "sha256" in t, f"Target {name} missing 'sha256'"
        # Check libmath has objects
        assert "objects" in targets["libmath"], "libmath missing 'objects'"
        assert len(targets["libmath"]["objects"]) == 3, "libmath should have 3 objects"
        for obj in targets["libmath"]["objects"]:
            assert "source" in obj, "Object missing 'source'"
            assert "sha256" in obj, "Object missing 'sha256'"
            assert "source_sha256" in obj, "Object missing 'source_sha256'"
        results["test_manifest_targets"] = True
    except Exception as e:
        results["test_manifest_targets"] = False
        print(f"FAIL test_manifest_targets: {e}")


def test_manifest_dependency_graph():
    """Manifest dependency_graph is correct"""
    try:
        with open("/app/manifest.json") as f:
            manifest = json.load(f)
        graph = manifest["dependency_graph"]
        assert "main_app" in graph, "Missing main_app in dependency_graph"
        assert set(graph["main_app"]) == {"libmath", "libutils"}, \
            f"main_app deps wrong: {graph['main_app']}"
        assert graph.get("libmath", []) == [], "libmath should have no deps"
        assert graph.get("libutils", []) == [], "libutils should have no deps"
        results["test_manifest_dependency_graph"] = True
    except Exception as e:
        results["test_manifest_dependency_graph"] = False
        print(f"FAIL test_manifest_dependency_graph: {e}")


def test_build_id_computation():
    """Build ID is SHA-256 of sorted concatenation of all artifact hashes"""
    try:
        with open("/app/manifest.json") as f:
            manifest = json.load(f)
        # Collect all artifact hashes
        all_hashes = []
        for name, target in sorted(manifest["targets"].items()):
            all_hashes.append(target["sha256"])
            if "objects" in target:
                for obj in target["objects"]:
                    all_hashes.append(obj["sha256"])
        # Sort and concatenate
        sorted_hashes = sorted(all_hashes)
        concat = "".join(sorted_hashes)
        expected_build_id = hashlib.sha256(concat.encode()).hexdigest()
        assert manifest["build_id"] == expected_build_id, \
            f"Build ID mismatch: expected {expected_build_id}, got {manifest['build_id']}"
        results["test_build_id_computation"] = True
    except Exception as e:
        results["test_build_id_computation"] = False
        print(f"FAIL test_build_id_computation: {e}")


def test_manifest_hashes_match_files():
    """SHA-256 hashes in manifest match actual artifact files"""
    try:
        with open("/app/manifest.json") as f:
            manifest = json.load(f)
        mismatches = []
        for name, target in manifest["targets"].items():
            output_path = os.path.join("/app", target["output"])
            if os.path.isfile(output_path):
                actual = sha256_file(output_path)
                if actual != target["sha256"]:
                    mismatches.append(f"{output_path}: expected {target['sha256']}, got {actual}")
        assert len(mismatches) == 0, f"Hash mismatches: {mismatches}"
        results["test_manifest_hashes_match_files"] = True
    except Exception as e:
        results["test_manifest_hashes_match_files"] = False
        print(f"FAIL test_manifest_hashes_match_files: {e}")


def test_verify_report_exists():
    """verify_report.json exists with correct structure"""
    try:
        path = "/app/verify_report.json"
        assert os.path.isfile(path), "verify_report.json not found"
        with open(path) as f:
            report = json.load(f)
        assert "verified" in report, "Missing 'verified' field"
        assert "build_id_match" in report, "Missing 'build_id_match'"
        assert "artifacts" in report, "Missing 'artifacts'"
        assert "total_artifacts" in report, "Missing 'total_artifacts'"
        assert "matched_artifacts" in report, "Missing 'matched_artifacts'"
        results["test_verify_report_exists"] = True
    except Exception as e:
        results["test_verify_report_exists"] = False
        print(f"FAIL test_verify_report_exists: {e}")


def test_verify_all_match():
    """Verification shows all artifacts matched"""
    try:
        with open("/app/verify_report.json") as f:
            report = json.load(f)
        assert report["verified"] == True, f"verified is {report['verified']}, expected True"
        assert report["build_id_match"] == True, f"build_id_match is {report['build_id_match']}"
        assert report["total_artifacts"] == report["matched_artifacts"], \
            f"Not all matched: {report['matched_artifacts']}/{report['total_artifacts']}"
        mismatches = report.get("mismatches", [])
        assert len(mismatches) == 0, f"Mismatches found: {mismatches}"
        results["test_verify_all_match"] = True
    except Exception as e:
        results["test_verify_all_match"] = False
        print(f"FAIL test_verify_all_match: {e}")


def test_archive_exists():
    """archive.tar exists and is a valid tar file"""
    try:
        path = "/app/archive.tar"
        assert os.path.isfile(path), "archive.tar not found"
        with tarfile.open(path, "r:") as tf:
            names = tf.getnames()
            assert len(names) > 0, "Archive is empty"
        results["test_archive_exists"] = True
    except Exception as e:
        results["test_archive_exists"] = False
        print(f"FAIL test_archive_exists: {e}")


def test_archive_deterministic():
    """Archive is deterministic: creating twice produces identical file"""
    try:
        # Run archive command twice
        result1 = subprocess.run(
            ["python3", "/app/reprobuild.py", "archive", "--output", "/app/archive_test1.tar"],
            capture_output=True, text=True, cwd="/app", timeout=30
        )
        assert result1.returncode == 0, f"First archive failed: {result1.stderr}"
        result2 = subprocess.run(
            ["python3", "/app/reprobuild.py", "archive", "--output", "/app/archive_test2.tar"],
            capture_output=True, text=True, cwd="/app", timeout=30
        )
        assert result2.returncode == 0, f"Second archive failed: {result2.stderr}"
        hash1 = sha256_file("/app/archive_test1.tar")
        hash2 = sha256_file("/app/archive_test2.tar")
        assert hash1 == hash2, f"Archives differ: {hash1} vs {hash2}"
        results["test_archive_deterministic"] = True
    except Exception as e:
        results["test_archive_deterministic"] = False
        print(f"FAIL test_archive_deterministic: {e}")
    finally:
        for f in ["/app/archive_test1.tar", "/app/archive_test2.tar"]:
            if os.path.exists(f):
                os.remove(f)


def test_archive_metadata():
    """Archive entries have correct metadata: mtime, permissions, uid/gid"""
    try:
        with tarfile.open("/app/archive.tar", "r:") as tf:
            for member in tf.getmembers():
                assert member.mtime == 1704067200, \
                    f"{member.name}: mtime={member.mtime}, expected 1704067200"
                assert member.uid == 0, f"{member.name}: uid={member.uid}, expected 0"
                assert member.gid == 0, f"{member.name}: gid={member.gid}, expected 0"
                if member.isfile():
                    assert member.mode == 0o644, \
                        f"{member.name}: mode={oct(member.mode)}, expected 0644"
                elif member.isdir():
                    assert member.mode == 0o755, \
                        f"{member.name}: mode={oct(member.mode)}, expected 0755"
        results["test_archive_metadata"] = True
    except Exception as e:
        results["test_archive_metadata"] = False
        print(f"FAIL test_archive_metadata: {e}")


def test_archive_sorted_entries():
    """Archive entries are sorted alphabetically"""
    try:
        with tarfile.open("/app/archive.tar", "r:") as tf:
            names = tf.getnames()
        sorted_names = sorted(names)
        assert names == sorted_names, \
            f"Entries not sorted. First diff at index where they differ."
        results["test_archive_sorted_entries"] = True
    except Exception as e:
        results["test_archive_sorted_entries"] = False
        print(f"FAIL test_archive_sorted_entries: {e}")


def test_archive_not_gzipped():
    """Archive is plain tar, not gzipped"""
    try:
        with open("/app/archive.tar", "rb") as f:
            magic = f.read(2)
        # Gzip starts with 0x1f 0x8b
        assert magic != b"\x1f\x8b", "Archive is gzipped, should be plain tar"
        results["test_archive_not_gzipped"] = True
    except Exception as e:
        results["test_archive_not_gzipped"] = False
        print(f"FAIL test_archive_not_gzipped: {e}")


def test_cli_build_command():
    """CLI build command works"""
    try:
        result = subprocess.run(
            ["python3", "/app/reprobuild.py", "build", "--help"],
            capture_output=True, text=True, timeout=10
        )
        assert result.returncode == 0, f"build --help failed: {result.stderr}"
        results["test_cli_build_command"] = True
    except Exception as e:
        results["test_cli_build_command"] = False
        print(f"FAIL test_cli_build_command: {e}")


def test_cli_verify_command():
    """CLI verify command works"""
    try:
        result = subprocess.run(
            ["python3", "/app/reprobuild.py", "verify", "--help"],
            capture_output=True, text=True, timeout=10
        )
        assert result.returncode == 0, f"verify --help failed: {result.stderr}"
        results["test_cli_verify_command"] = True
    except Exception as e:
        results["test_cli_verify_command"] = False
        print(f"FAIL test_cli_verify_command: {e}")


def test_cli_clean_command():
    """CLI clean command works"""
    try:
        result = subprocess.run(
            ["python3", "/app/reprobuild.py", "clean", "--help"],
            capture_output=True, text=True, timeout=10
        )
        assert result.returncode == 0, f"clean --help failed: {result.stderr}"
        results["test_cli_clean_command"] = True
    except Exception as e:
        results["test_cli_clean_command"] = False
        print(f"FAIL test_cli_clean_command: {e}")


def test_cli_manifest_command():
    """CLI manifest command works"""
    try:
        result = subprocess.run(
            ["python3", "/app/reprobuild.py", "manifest", "--help"],
            capture_output=True, text=True, timeout=10
        )
        assert result.returncode == 0, f"manifest --help failed: {result.stderr}"
        results["test_cli_manifest_command"] = True
    except Exception as e:
        results["test_cli_manifest_command"] = False
        print(f"FAIL test_cli_manifest_command: {e}")


def test_cli_archive_command():
    """CLI archive command works"""
    try:
        result = subprocess.run(
            ["python3", "/app/reprobuild.py", "archive", "--help"],
            capture_output=True, text=True, timeout=10
        )
        assert result.returncode == 0, f"archive --help failed: {result.stderr}"
        results["test_cli_archive_command"] = True
    except Exception as e:
        results["test_cli_archive_command"] = False
        print(f"FAIL test_cli_archive_command: {e}")


def test_transitive_header_deps():
    """Header dependency scanning is transitive: ops.h includes constants.h"""
    try:
        with open("/app/build/.deps.json") as f:
            deps = json.load(f)
        # add.c includes math/ops.h, which includes math/constants.h
        # So add.o should depend on both ops.h AND constants.h
        found = False
        for key, val in deps.items():
            if "add" in key:
                val_str = json.dumps(val)
                if "constants.h" in val_str:
                    found = True
                    break
        assert found, "Transitive header dep (constants.h via ops.h) not tracked for add.o"
        results["test_transitive_header_deps"] = True
    except Exception as e:
        results["test_transitive_header_deps"] = False
        print(f"FAIL test_transitive_header_deps: {e}")


def test_relative_paths_in_manifest():
    """All paths in manifest are relative to project root"""
    try:
        with open("/app/manifest.json") as f:
            manifest = json.load(f)
        for name, target in manifest["targets"].items():
            assert not target["output"].startswith("/"), \
                f"Target {name} output path is absolute: {target['output']}"
            if "objects" in target:
                for obj in target["objects"]:
                    assert not obj["source"].startswith("/"), \
                        f"Source path is absolute: {obj['source']}"
                    assert not obj["object"].startswith("/"), \
                        f"Object path is absolute: {obj['object']}"
        results["test_relative_paths_in_manifest"] = True
    except Exception as e:
        results["test_relative_paths_in_manifest"] = False
        print(f"FAIL test_relative_paths_in_manifest: {e}")


def test_manifest_object_dep_hashes():
    """Objects in manifest include dependency_hashes for headers"""
    try:
        with open("/app/manifest.json") as f:
            manifest = json.load(f)
        # Check libmath objects have dependency info
        libmath = manifest["targets"]["libmath"]
        for obj in libmath["objects"]:
            assert "dependencies" in obj or "dependency_hashes" in obj, \
                f"Object {obj['source']} missing dependency info"
            if "dependency_hashes" in obj:
                assert len(obj["dependency_hashes"]) > 0, \
                    f"Object {obj['source']} has empty dependency_hashes"
        results["test_manifest_object_dep_hashes"] = True
    except Exception as e:
        results["test_manifest_object_dep_hashes"] = False
        print(f"FAIL test_manifest_object_dep_hashes: {e}")


def test_sorted_ar_members():
    """Static libraries have members in sorted order"""
    try:
        result = subprocess.run(
            ["ar", "t", "/app/build/libmath.a"],
            capture_output=True, text=True, timeout=10
        )
        assert result.returncode == 0, f"ar t failed: {result.stderr}"
        members = result.stdout.strip().split("\n")
        sorted_members = sorted(members)
        assert members == sorted_members, \
            f"Library members not sorted: {members} vs {sorted_members}"
        results["test_sorted_ar_members"] = True
    except Exception as e:
        results["test_sorted_ar_members"] = False
        print(f"FAIL test_sorted_ar_members: {e}")


def test_build_reproducibility():
    """Full build is reproducible: clean + rebuild produces same hashes"""
    try:
        # Read current manifest
        with open("/app/manifest.json") as f:
            original = json.load(f)
        original_id = original["build_id"]
        # Clean and rebuild
        subprocess.run(
            ["python3", "/app/reprobuild.py", "clean"],
            capture_output=True, text=True, cwd="/app", timeout=30
        )
        subprocess.run(
            ["python3", "/app/reprobuild.py", "build"],
            capture_output=True, text=True, cwd="/app", timeout=60
        )
        subprocess.run(
            ["python3", "/app/reprobuild.py", "manifest"],
            capture_output=True, text=True, cwd="/app", timeout=30
        )
        with open("/app/manifest.json") as f:
            rebuilt = json.load(f)
        assert original_id == rebuilt["build_id"], \
            f"Build IDs differ: {original_id} vs {rebuilt['build_id']}"
        results["test_build_reproducibility"] = True
    except Exception as e:
        results["test_build_reproducibility"] = False
        print(f"FAIL test_build_reproducibility: {e}")


def test_no_shell_injection():
    """subprocess calls use list form, not shell=True with f-strings"""
    try:
        with open("/app/reprobuild.py") as f:
            code = f.read()
        # Check for dangerous patterns
        import re
        dangerous = re.findall(r'subprocess\.\w+\([^)]*shell\s*=\s*True[^)]*\)', code)
        # Allow shell=True only if no f-strings or .format() in the same call
        for match in dangerous:
            assert 'f"' not in match and 'f\'' not in match and '.format(' not in match, \
                f"Found shell=True with string interpolation: {match[:100]}"
        results["test_no_shell_injection"] = True
    except Exception as e:
        results["test_no_shell_injection"] = False
        print(f"FAIL test_no_shell_injection: {e}")


def test_code_organization():
    """Code is organized into multiple functions/classes"""
    try:
        with open("/app/reprobuild.py") as f:
            code = f.read()
        import re
        functions = re.findall(r'def \w+', code)
        classes = re.findall(r'class \w+', code)
        total = len(functions) + len(classes)
        assert total >= 5, f"Only {total} functions/classes found, expected at least 5"
        results["test_code_organization"] = True
    except Exception as e:
        results["test_code_organization"] = False
        print(f"FAIL test_code_organization: {e}")


if __name__ == "__main__":
    test_functions = [(k, v) for k, v in sorted(globals().items())
                      if k.startswith("test_") and callable(v)]
    for name, fn in test_functions:
        print(f"Running {name}...", end=" ")
        fn()
        status = "PASS" if results.get(name, False) else "FAIL"
        print(status)

    passed = sum(1 for v in results.values() if v)
    total = len(results)
    print(f"\nPassed: {passed}/{total}")

    reward = 1 if passed == total else 0
    os.makedirs("/logs/verifier", exist_ok=True)
    with open("/logs/verifier/reward.txt", "w") as f:
        f.write(str(reward))

    with open("/logs/verifier/details.json", "w") as f:
        json.dump(results, f, indent=2)
