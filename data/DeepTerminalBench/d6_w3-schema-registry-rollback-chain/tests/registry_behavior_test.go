package registry

import (
	"errors"
	"testing"

	"schema-registry/internal/schema"
)

func TestRegisterRejectsIncompatibleTransition(t *testing.T) {
	v1 := mustSchema(1, map[string]schema.Field{
		"id": {Type: "string", Required: true},
	})
	v2 := mustSchema(2, map[string]schema.Field{
		"id":     {Type: "string", Required: true},
		"region": {Type: "string", Required: true, Default: "us-east-1"},
	})

	r, err := NewRegistry([]schema.Schema{v1, v2})
	if err != nil {
		t.Fatalf("new registry: %v", err)
	}

	badV3 := mustSchema(3, map[string]schema.Field{
		"id":     {Type: "int", Required: true},
		"region": {Type: "string", Required: true, Default: "us-east-1"},
	})
	if err := r.Register(badV3); err == nil {
		t.Fatalf("expected register to fail for incompatible transition")
	}
}

func TestRegisterAcceptsForwardCompatibleCandidate(t *testing.T) {
	v1 := mustSchema(1, map[string]schema.Field{
		"id": {Type: "string", Required: true},
	})
	r, err := NewRegistry([]schema.Schema{v1})
	if err != nil {
		t.Fatalf("new registry: %v", err)
	}

	v2 := mustSchema(2, map[string]schema.Field{
		"id":     {Type: "string", Required: true},
		"region": {Type: "string", Required: true, Default: "us-east-1"},
	})
	if err := r.Register(v2); err != nil {
		t.Fatalf("expected forward-compatible candidate to be accepted, got %v", err)
	}
}

func TestBestVersionForClientRollsBackFromIncompatibleLatest(t *testing.T) {
	v1 := mustSchema(1, map[string]schema.Field{
		"id": {Type: "string", Required: true},
	})
	v2 := mustSchema(2, map[string]schema.Field{
		"id":     {Type: "string", Required: true},
		"region": {Type: "string", Required: true, Default: "us-east-1"},
	})
	v3 := mustSchema(3, map[string]schema.Field{
		"id":     {Type: "int", Required: true},
		"region": {Type: "string", Required: true, Default: "us-east-1"},
	})

	r, err := NewRegistry([]schema.Schema{v1, v2, v3})
	if err != nil {
		t.Fatalf("new registry: %v", err)
	}

	selected, err := r.BestVersionForClient(2)
	if err != nil {
		t.Fatalf("best version: %v", err)
	}
	if selected != 2 {
		t.Fatalf("expected rollback to version 2, got %d", selected)
	}
}

func TestBestVersionForClientUsesForwardCompatibleHigherVersion(t *testing.T) {
	v1 := mustSchema(1, map[string]schema.Field{
		"id": {Type: "string", Required: true},
	})
	v2 := mustSchema(2, map[string]schema.Field{
		"id":     {Type: "string", Required: true},
		"region": {Type: "string", Required: true, Default: "us-east-1"},
	})
	r, err := NewRegistry([]schema.Schema{v1, v2})
	if err != nil {
		t.Fatalf("new registry: %v", err)
	}

	selected, err := r.BestVersionForClient(1)
	if err != nil {
		t.Fatalf("best version: %v", err)
	}
	if selected != 2 {
		t.Fatalf("expected higher forward-compatible version 2, got %d", selected)
	}
}

func TestBestVersionForClientUsesMigrationPath(t *testing.T) {
	v1 := mustSchema(1, map[string]schema.Field{
		"id":     {Type: "string", Required: true},
		"legacy": {Type: "string", Required: false},
	})
	v2 := mustSchema(2, map[string]schema.Field{
		"id":     {Type: "string", Required: true},
		"legacy": {Type: "string", Required: false, Deprecated: true},
	})
	v3 := mustSchema(3, map[string]schema.Field{
		"id": {Type: "string", Required: true},
	})

	r, err := NewRegistry([]schema.Schema{v1, v2, v3})
	if err != nil {
		t.Fatalf("new registry: %v", err)
	}

	if err := schema.ValidateTransition(v1, v3); err == nil {
		t.Fatalf("expected direct v1 -> v3 transition to be invalid")
	}
	if err := schema.ValidateTransition(v1, v2); err != nil {
		t.Fatalf("expected v1 -> v2 transition to be valid, got %v", err)
	}
	if err := schema.ValidateTransition(v2, v3); err != nil {
		t.Fatalf("expected v2 -> v3 transition to be valid, got %v", err)
	}

	selected, err := r.BestVersionForClient(1)
	if err != nil {
		t.Fatalf("best version: %v", err)
	}
	if selected != 3 {
		t.Fatalf("expected version 3 to be selected through migration path, got %d", selected)
	}
}


func TestBestVersionForClientUsesNearestLowerBaseline(t *testing.T) {
	v2 := mustSchema(2, map[string]schema.Field{
		"id": {Type: "string", Required: true},
	})
	v3 := mustSchema(3, map[string]schema.Field{
		"id": {Type: "string", Required: true},
	})
	r, err := NewRegistry([]schema.Schema{v2, v3})
	if err != nil {
		t.Fatalf("new registry: %v", err)
	}

	selected, err := r.BestVersionForClient(99)
	if err != nil {
		t.Fatalf("best version: %v", err)
	}
	if selected != 3 {
		t.Fatalf("expected latest compatible version 3, got %d", selected)
	}
}

func TestBestVersionForClientReturnsErrNoCompatibleSchema(t *testing.T) {
	v2 := mustSchema(2, map[string]schema.Field{
		"id": {Type: "string", Required: true},
	})
	r, err := NewRegistry([]schema.Schema{v2})
	if err != nil {
		t.Fatalf("new registry: %v", err)
	}

	_, err = r.BestVersionForClient(1)
	if !errors.Is(err, ErrNoCompatibleSchema) {
		t.Fatalf("expected ErrNoCompatibleSchema, got %v", err)
	}
}

func mustSchema(version int, fields map[string]schema.Field) schema.Schema {
	return schema.Schema{
		Version: version,
		Name:    "user_profile",
		Fields:  fields,
	}
}
