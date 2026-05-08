package schema

import (
	"fmt"
	"math"
)

func ValidateTransition(previous, candidate Schema) error {
	candidateByLogical, err := logicalFieldIndex(candidate)
	if err != nil {
		return err
	}

	for fieldName, candField := range candidate.Fields {
		if !isSupportedType(candField.Type) {
			return fmt.Errorf("%w: field %q uses unsupported type %q", ErrIncompatibleTransition, fieldName, candField.Type)
		}
		if candField.Default != nil && !valueMatchesType(candField.Type, candField.Default) {
			return fmt.Errorf("%w: field %q has default with wrong type", ErrIncompatibleTransition, fieldName)
		}
	}

	for prevName, prevField := range previous.Fields {
		candName, candField, found := candidateByLogical.lookup(prevName)
		if !found {
			if !prevField.Required && prevField.Deprecated {
				continue
			}
			return fmt.Errorf("%w: removed field %q is not optional+deprecated", ErrIncompatibleTransition, prevName)
		}
		if prevField.Type != candField.Type {
			return fmt.Errorf("%w: field %q changed type from %s to %s", ErrIncompatibleTransition, prevName, prevField.Type, candField.Type)
		}
		if prevName != candName {
			if !containsAlias(candField.Aliases, prevName) {
				return fmt.Errorf("%w: renamed field %q must keep alias", ErrIncompatibleTransition, prevName)
			}
		}
	}

	previousByLogical, err := logicalFieldIndex(previous)
	if err != nil {
		return err
	}
	for candName, candField := range candidate.Fields {
		_, _, existed := previousByLogical.lookup(candName)
		if !existed {
			for _, alias := range candField.Aliases {
				if _, _, aliasExisted := previousByLogical.lookup(alias); aliasExisted {
					existed = true
					break
				}
			}
		}
		if existed {
			continue
		}
		if candField.Required && candField.Default == nil {
			return fmt.Errorf("%w: added required field %q must provide default", ErrIncompatibleTransition, candName)
		}
	}

	return nil
}

func MutuallyCompatible(a, b Schema) bool {
	return ValidateTransition(a, b) == nil && ValidateTransition(b, a) == nil
}

type logicalIndex struct {
	canonical map[string]Field
	aliasTo   map[string]string
}

func logicalFieldIndex(s Schema) (logicalIndex, error) {
	idx := logicalIndex{
		canonical: make(map[string]Field, len(s.Fields)),
		aliasTo:   map[string]string{},
	}
	for name, field := range s.Fields {
		idx.canonical[name] = field
		if prev, exists := idx.aliasTo[name]; exists && prev != name {
			return logicalIndex{}, fmt.Errorf("%w: duplicate logical key %q", ErrIncompatibleTransition, name)
		}
		idx.aliasTo[name] = name
		for _, alias := range field.Aliases {
			if prev, exists := idx.aliasTo[alias]; exists && prev != name {
				return logicalIndex{}, fmt.Errorf("%w: alias %q conflicts between %q and %q", ErrIncompatibleTransition, alias, prev, name)
			}
			idx.aliasTo[alias] = name
		}
	}
	return idx, nil
}

func (i logicalIndex) lookup(logical string) (string, Field, bool) {
	canonical, ok := i.aliasTo[logical]
	if !ok {
		return "", Field{}, false
	}
	field := i.canonical[canonical]
	return canonical, field, true
}

func containsAlias(aliases []string, target string) bool {
	for _, a := range aliases {
		if a == target {
			return true
		}
	}
	return false
}

func isSupportedType(typeName string) bool {
	switch typeName {
	case "string", "int", "bool":
		return true
	default:
		return false
	}
}

func valueMatchesType(typeName string, value any) bool {
	switch typeName {
	case "string":
		_, ok := value.(string)
		return ok
	case "bool":
		_, ok := value.(bool)
		return ok
	case "int":
		switch v := value.(type) {
		case int, int8, int16, int32, int64:
			return true
		case uint, uint8, uint16, uint32, uint64:
			return true
		case float32:
			return math.Trunc(float64(v)) == float64(v)
		case float64:
			return math.Trunc(v) == v
		default:
			return false
		}
	default:
		return false
	}
}
