package schema

import (
	"fmt"
	"reflect"
)

func NormalizePayload(target Schema, payload map[string]any) (map[string]any, error) {
	out := make(map[string]any, len(target.Fields))
	logical, err := logicalFieldIndex(target)
	if err != nil {
		return nil, err
	}

	for fieldName := range target.Fields {
		if value, ok := payload[fieldName]; ok {
			out[fieldName] = value
		}
	}

	for inKey, value := range payload {
		canonical, _, found := logical.lookup(inKey)
		if !found {
			continue
		}
		if inKey == canonical {
			continue
		}
		if existing, exists := out[canonical]; exists {
			if !reflect.DeepEqual(existing, value) {
				return nil, fmt.Errorf("conflicting payload values for field %s", canonical)
			}
			continue
		}
		out[canonical] = value
	}

	for fieldName, field := range target.Fields {
		if !isSupportedType(field.Type) {
			return nil, fmt.Errorf("unsupported field type for %s", fieldName)
		}
		if _, ok := out[fieldName]; !ok && field.Default != nil {
			if !valueMatchesType(field.Type, field.Default) {
				return nil, fmt.Errorf("default type mismatch for %s", fieldName)
			}
			out[fieldName] = field.Default
		}
		if value, ok := out[fieldName]; ok {
			if !valueMatchesType(field.Type, value) {
				return nil, fmt.Errorf("type mismatch for %s", fieldName)
			}
		}
		if field.Required {
			if _, ok := out[fieldName]; !ok {
				return nil, fmt.Errorf("%w: %s", ErrMissingRequiredField, fieldName)
			}
		}
	}

	return out, nil
}
