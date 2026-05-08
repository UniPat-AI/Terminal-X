package schema

import "fmt"

// ValidateTransition checks whether candidate can replace previous.
// BUG: it only checks direct-name type conflicts and misses aliases, defaults,
// and removal/addition compatibility constraints.
func ValidateTransition(previous, candidate Schema) error {
	for name, oldField := range previous.Fields {
		if newField, ok := candidate.Fields[name]; ok {
			if oldField.Type != newField.Type {
				return fmt.Errorf("%w: field %q changed type from %s to %s", ErrIncompatibleTransition, name, oldField.Type, newField.Type)
			}
		}
	}
	return nil
}

// BUG: mutual compatibility should validate both directions.
func MutuallyCompatible(a, b Schema) bool {
	return ValidateTransition(a, b) == nil
}
