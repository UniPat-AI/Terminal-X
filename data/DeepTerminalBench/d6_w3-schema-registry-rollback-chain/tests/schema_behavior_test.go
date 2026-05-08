package schema

import (
	"path/filepath"
	"testing"
)

func TestValidateTransitionRules(t *testing.T) {
	previous := Schema{
		Version: 1,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
			"name": {Type: "string", Required: true},
			"email": {Type: "string", Required: false, Deprecated: true},
		},
	}

	candidateValid := Schema{
		Version: 2,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
			"full_name": {Type: "string", Required: true, Aliases: []string{"name"}},
			"timezone": {Type: "string", Required: true, Default: "UTC"},
		},
	}
	if err := ValidateTransition(previous, candidateValid); err != nil {
		t.Fatalf("expected valid transition, got %v", err)
	}

	missingAlias := candidateValid
	missingAlias.Fields = cloneFields(candidateValid.Fields)
	fullName := missingAlias.Fields["full_name"]
	fullName.Aliases = nil
	missingAlias.Fields["full_name"] = fullName
	if err := ValidateTransition(previous, missingAlias); err == nil {
		t.Fatalf("expected rename without alias to fail")
	}

	requiredWithoutDefault := candidateValid
	requiredWithoutDefault.Fields = cloneFields(candidateValid.Fields)
	tz := requiredWithoutDefault.Fields["timezone"]
	tz.Default = nil
	requiredWithoutDefault.Fields["timezone"] = tz
	if err := ValidateTransition(previous, requiredWithoutDefault); err == nil {
		t.Fatalf("expected required field without default to fail")
	}

	typeChange := candidateValid
	typeChange.Fields = cloneFields(candidateValid.Fields)
	id := typeChange.Fields["id"]
	id.Type = "int"
	typeChange.Fields["id"] = id
	if err := ValidateTransition(previous, typeChange); err == nil {
		t.Fatalf("expected type change to fail")
	}

	removingNonDeprecated := previous
	removingNonDeprecated.Fields = map[string]Field{
		"id": {Type: "string", Required: true},
		"name": {Type: "string", Required: true},
		"email": {Type: "string", Required: false, Deprecated: false},
	}
	if err := ValidateTransition(removingNonDeprecated, candidateValid); err == nil {
		t.Fatalf("expected removal of non-deprecated field to fail")
	}
}

func TestNormalizePayloadSupportsAliasesAndDefaults(t *testing.T) {
	target := Schema{
		Version: 2,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
			"full_name": {Type: "string", Required: true, Aliases: []string{"name"}},
			"timezone": {Type: "string", Required: false, Default: "UTC"},
		},
	}

	payload := map[string]any{
		"id":      "u-001",
		"name":    "Ada Lovelace",
		"ignored": "drop-me",
	}

	normalized, err := NormalizePayload(target, payload)
	if err != nil {
		t.Fatalf("normalize failed: %v", err)
	}
	if _, hasOld := normalized["name"]; hasOld {
		t.Fatalf("normalized payload should not keep alias keys")
	}
	if normalized["full_name"] != "Ada Lovelace" {
		t.Fatalf("expected alias to map to full_name")
	}
	if normalized["timezone"] != "UTC" {
		t.Fatalf("expected default timezone to be populated")
	}
	if _, ok := normalized["ignored"]; ok {
		t.Fatalf("unknown payload key should not appear in normalized output")
	}
}

func TestNormalizePayloadMissingRequiredFails(t *testing.T) {
	target := Schema{
		Version: 1,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
		},
	}

	_, err := NormalizePayload(target, map[string]any{"ignored": "x"})
	if err == nil {
		t.Fatalf("expected missing required field error")
	}
}

func TestNormalizePayloadTreatsNullAsProvidedValue(t *testing.T) {
	target := Schema{
		Version: 1,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
		},
	}

	_, err := NormalizePayload(target, map[string]any{"id": nil})
	if err == nil {
		t.Fatalf("expected null for string field to fail type validation")
	}
}

func TestNormalizePayloadConflictingCanonicalAndAliasFails(t *testing.T) {
	target := Schema{
		Version: 2,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
			"full_name": {Type: "string", Required: true, Aliases: []string{"name"}},
		},
	}

	_, err := NormalizePayload(target, map[string]any{
		"id":        "u-100",
		"full_name": "Ada",
		"name":      "Grace",
	})
	if err == nil {
		t.Fatalf("expected normalization to fail on conflicting canonical and alias values")
	}
}

func TestNormalizePayloadCanonicalAndAliasSameValueIsAllowed(t *testing.T) {
	target := Schema{
		Version: 2,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
			"full_name": {Type: "string", Required: true, Aliases: []string{"name"}},
		},
	}

	normalized, err := NormalizePayload(target, map[string]any{
		"id":        "u-100",
		"full_name": "Ada",
		"name":      "Ada",
	})
	if err != nil {
		t.Fatalf("expected normalization to succeed when canonical and alias values match: %v", err)
	}
	if normalized["full_name"] != "Ada" {
		t.Fatalf("expected canonical full_name to remain in output")
	}
	if _, ok := normalized["name"]; ok {
		t.Fatalf("alias key should not appear in normalized output")
	}
}

func TestValidateTransitionRejectsAliasCollision(t *testing.T) {
	previous := Schema{
		Version: 1,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
		},
	}
	candidate := Schema{
		Version: 2,
		Name:    "user_profile",
		Fields: map[string]Field{
			"id":         {Type: "string", Required: true},
			"owner_name": {Type: "string", Required: false, Aliases: []string{"name"}},
			"user_name":  {Type: "string", Required: false, Aliases: []string{"name"}},
		},
	}

	if err := ValidateTransition(previous, candidate); err == nil {
		t.Fatalf("expected alias collision to make transition invalid")
	}
}

func TestValidateTransitionRejectsUnsupportedOrMismatchedDefaults(t *testing.T) {
	previous := Schema{
		Version: 1,
		Name:    "x",
		Fields: map[string]Field{
			"id": {Type: "string", Required: true},
		},
	}

	unsupportedType := Schema{
		Version: 2,
		Name:    "x",
		Fields: map[string]Field{
			"id":     {Type: "string", Required: true},
			"active": {Type: "boolean", Required: false},
		},
	}
	if err := ValidateTransition(previous, unsupportedType); err == nil {
		t.Fatalf("expected unsupported type to fail transition validation")
	}

	badDefaultType := Schema{
		Version: 2,
		Name:    "x",
		Fields: map[string]Field{
			"id":     {Type: "string", Required: true},
			"active": {Type: "bool", Required: false, Default: "true"},
		},
	}
	if err := ValidateTransition(previous, badDefaultType); err == nil {
		t.Fatalf("expected mismatched default type to fail transition validation")
	}
}

func TestNormalizePayloadRejectsWrongValueType(t *testing.T) {
	target := Schema{
		Version: 2,
		Name:    "x",
		Fields: map[string]Field{
			"id":     {Type: "string", Required: true},
			"age":    {Type: "int", Required: true},
			"active": {Type: "bool", Required: false, Default: true},
		},
	}

	_, err := NormalizePayload(target, map[string]any{
		"id":  "u-1",
		"age": "30",
	})
	if err == nil {
		t.Fatalf("expected wrong runtime value type to fail normalization")
	}

	_, err = NormalizePayload(target, map[string]any{
		"id":  "u-1",
		"age": 30,
	})
	if err != nil {
		t.Fatalf("expected valid typed payload to pass normalization: %v", err)
	}
}

func TestBundledSchemasFormCompatibleChain(t *testing.T) {
	v1, err := LoadSchema(filepath.Join("..", "..", "schemas", "user_v1.json"))
	if err != nil {
		t.Fatalf("load v1: %v", err)
	}
	v2, err := LoadSchema(filepath.Join("..", "..", "schemas", "user_v2.json"))
	if err != nil {
		t.Fatalf("load v2: %v", err)
	}
	v3, err := LoadSchema(filepath.Join("..", "..", "schemas", "user_v3.json"))
	if err != nil {
		t.Fatalf("load v3: %v", err)
	}

	if err := ValidateTransition(v1, v2); err != nil {
		t.Fatalf("v1 -> v2 should be valid: %v", err)
	}
	if err := ValidateTransition(v2, v3); err != nil {
		t.Fatalf("v2 -> v3 should be valid: %v", err)
	}
}

func cloneFields(in map[string]Field) map[string]Field {
	out := make(map[string]Field, len(in))
	for k, v := range in {
		copyAliases := make([]string, len(v.Aliases))
		copy(copyAliases, v.Aliases)
		v.Aliases = copyAliases
		out[k] = v
	}
	return out
}
