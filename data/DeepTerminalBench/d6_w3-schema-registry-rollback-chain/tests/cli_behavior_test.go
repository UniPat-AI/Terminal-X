package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestCLICheckAcceptsValidTransition(t *testing.T) {
	root := projectRoot(t)
	v1 := filepath.Join(root, "schemas", "user_v1.json")
	v2 := filepath.Join(root, "schemas", "user_v2.json")

	_, stderr, err := runCtl(t, "check", v1, v2)
	if err != nil {
		t.Fatalf("check command failed: %v; stderr=%s", err, stderr)
	}
}

func TestCLICheckRejectsRenameWithoutAlias(t *testing.T) {
	_, _, err := runCtl(t, "check", "/tests/fixtures/check_missing_alias/prev.json", "/tests/fixtures/check_missing_alias/cand.json")
	if err == nil {
		t.Fatalf("expected check to fail for rename without alias")
	}
}

func TestCLICheckRejectsRequiredFieldWithoutDefault(t *testing.T) {
	_, _, err := runCtl(t, "check", "/tests/fixtures/check_required_no_default/prev.json", "/tests/fixtures/check_required_no_default/cand.json")
	if err == nil {
		t.Fatalf("expected check to fail for required field without default")
	}
}

func TestCLICheckRejectsDefaultTypeMismatch(t *testing.T) {
	_, _, err := runCtl(t, "check", "/tests/fixtures/check_default_type_mismatch/prev.json", "/tests/fixtures/check_default_type_mismatch/cand.json")
	if err == nil {
		t.Fatalf("expected check to fail when default value type does not match field type")
	}
}

func TestCLINormalizeMapsAliasAndDefault(t *testing.T) {
	root := projectRoot(t)
	schemaPath := filepath.Join(root, "schemas", "user_v2.json")
	payload := `{"id":"u-1","name":"Ada"}`

	stdout, stderr, err := runCtl(t, "normalize", schemaPath, payload)
	if err != nil {
		t.Fatalf("normalize command failed: %v; stderr=%s", err, stderr)
	}

	var got map[string]any
	if err := json.Unmarshal([]byte(strings.TrimSpace(stdout)), &got); err != nil {
		t.Fatalf("normalize output is not valid json: %v; raw=%q", err, stdout)
	}

	if got["full_name"] != "Ada" {
		t.Fatalf("expected full_name to be Ada, got %#v", got["full_name"])
	}
	if got["timezone"] != "UTC" {
		t.Fatalf("expected timezone default UTC, got %#v", got["timezone"])
	}
	if _, ok := got["name"]; ok {
		t.Fatalf("normalized output must not expose alias key name")
	}
}

func TestCLINegotiateRollsBackFromIncompatibleLatest(t *testing.T) {
	stdout, stderr, err := runCtl(t, "negotiate", "/tests/fixtures/rollback", "2")
	if err != nil {
		t.Fatalf("negotiate command failed: %v; stderr=%s", err, stderr)
	}
	if strings.TrimSpace(stdout) != "2" {
		t.Fatalf("expected negotiated version 2, got %q", stdout)
	}
}

func TestCLINegotiateFailsWithoutLowerOrExactBaseline(t *testing.T) {
	_, stderr, err := runCtl(t, "negotiate", "/tests/fixtures/no_lower", "1")
	if err == nil {
		t.Fatalf("expected negotiate to fail when there is no exact or lower baseline")
	}
	if !strings.Contains(stderr, "no compatible schema") {
		t.Fatalf("expected no compatible schema error, got stderr=%q", stderr)
	}
}

func TestCLINegotiateUsesMigrationPath(t *testing.T) {
	stdout, stderr, err := runCtl(t, "negotiate", "/tests/fixtures/path_migration", "1")
	if err != nil {
		t.Fatalf("negotiate command failed: %v; stderr=%s", err, stderr)
	}
	if strings.TrimSpace(stdout) != "3" {
		t.Fatalf("expected negotiated version 3 via migration path, got %q", stdout)
	}
}

func runCtl(t *testing.T, args ...string) (string, string, error) {
	t.Helper()
	cmd := exec.Command("go", append([]string{"run", "./cmd/registryctl"}, args...)...)
	cmd.Dir = projectRoot(t)
	cmd.Env = os.Environ()
	var stdout strings.Builder
	var stderr strings.Builder
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	err := cmd.Run()
	return stdout.String(), stderr.String(), err
}

func projectRoot(t *testing.T) string {
	t.Helper()
	wd, err := os.Getwd()
	if err != nil {
		t.Fatalf("getwd failed: %v", err)
	}
	return filepath.Clean(filepath.Join(wd, "..", ".."))
}
