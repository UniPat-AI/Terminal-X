package schema

import "errors"

var (
	ErrIncompatibleTransition = errors.New("incompatible schema transition")
	ErrMissingRequiredField   = errors.New("missing required field")
)
