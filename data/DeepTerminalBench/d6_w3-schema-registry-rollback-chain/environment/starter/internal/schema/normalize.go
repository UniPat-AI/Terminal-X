package schema

import "fmt"

// NormalizePayload returns a canonical payload for target schema.
// BUG: aliases are ignored and defaults are not applied.
func NormalizePayload(target Schema, payload map[string]any) (map[string]any, error) {
	out := make(map[string]any, len(target.Fields))

	for fieldName := range target.Fields {
		if v, ok := payload[fieldName]; ok {
			out[fieldName] = v
		}
	}

	for fieldName, field := range target.Fields {
		if field.Required {
			if _, ok := out[fieldName]; !ok {
				return nil, fmt.Errorf("%w: %s", ErrMissingRequiredField, fieldName)
			}
		}
	}

	return out, nil
}
