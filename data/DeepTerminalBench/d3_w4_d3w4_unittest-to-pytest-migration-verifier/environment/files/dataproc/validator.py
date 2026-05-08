"""Schema validation module for data records."""

import re
import logging

logger = logging.getLogger(__name__)


class ValidationError(Exception):
    """Raised when validation fails."""
    def __init__(self, message, errors=None):
        super().__init__(message)
        self.errors = errors or []


class SchemaValidator:
    """Validate data records against a schema definition."""

    VALID_TYPES = {'str', 'int', 'float', 'bool', 'list', 'dict', 'any'}

    def __init__(self, schema):
        """Initialize with a schema dict.

        Schema format:
        {
            "field_name": {
                "type": "str|int|float|bool|list|dict|any",
                "required": True/False,
                "min": <number>,  # for int/float
                "max": <number>,  # for int/float
                "pattern": <regex>,  # for str
                "min_length": <int>,  # for str/list
                "max_length": <int>,  # for str/list
                "choices": [<values>],  # allowed values
            }
        }
        """
        self.schema = schema
        self._validate_schema()

    def _validate_schema(self):
        """Check that the schema definition itself is valid."""
        for field_name, rules in self.schema.items():
            if 'type' not in rules:
                raise ValueError(f"Schema field '{field_name}' missing 'type'")
            if rules['type'] not in self.VALID_TYPES:
                raise ValueError(f"Invalid type '{rules['type']}' for field '{field_name}'")

    def validate(self, record):
        """Validate a single record against the schema.

        Returns (is_valid, errors) tuple.
        """
        errors = []

        for field_name, rules in self.schema.items():
            required = rules.get('required', False)

            if field_name not in record:
                if required:
                    errors.append(f"Missing required field: {field_name}")
                continue

            value = record[field_name]

            # Type check
            expected_type = rules['type']
            if expected_type != 'any':
                type_map = {
                    'str': str, 'int': int, 'float': (int, float),
                    'bool': bool, 'list': list, 'dict': dict
                }
                expected = type_map[expected_type]
                if not isinstance(value, expected):
                    errors.append(
                        f"Field '{field_name}': expected {expected_type}, "
                        f"got {type(value).__name__}"
                    )
                    continue

            # Range checks for numbers
            if expected_type in ('int', 'float'):
                if 'min' in rules and value < rules['min']:
                    errors.append(
                        f"Field '{field_name}': value {value} below minimum {rules['min']}"
                    )
                if 'max' in rules and value > rules['max']:
                    errors.append(
                        f"Field '{field_name}': value {value} above maximum {rules['max']}"
                    )

            # String checks
            if expected_type == 'str':
                if 'pattern' in rules:
                    if not re.match(rules['pattern'], value):
                        errors.append(
                            f"Field '{field_name}': value does not match pattern '{rules['pattern']}'"
                        )
                if 'min_length' in rules and len(value) < rules['min_length']:
                    errors.append(
                        f"Field '{field_name}': length {len(value)} below minimum {rules['min_length']}"
                    )
                if 'max_length' in rules and len(value) > rules['max_length']:
                    errors.append(
                        f"Field '{field_name}': length {len(value)} above maximum {rules['max_length']}"
                    )

            # Length checks for lists
            if expected_type == 'list':
                if 'min_length' in rules and len(value) < rules['min_length']:
                    errors.append(
                        f"Field '{field_name}': list length {len(value)} below minimum {rules['min_length']}"
                    )
                if 'max_length' in rules and len(value) > rules['max_length']:
                    errors.append(
                        f"Field '{field_name}': list length {len(value)} above maximum {rules['max_length']}"
                    )

            # Choices check
            if 'choices' in rules and value not in rules['choices']:
                errors.append(
                    f"Field '{field_name}': value '{value}' not in allowed choices"
                )

        # Check for extra fields not in schema
        for field_name in record:
            if field_name not in self.schema:
                logger.warning(f"Extra field not in schema: {field_name}")

        is_valid = len(errors) == 0
        return is_valid, errors

    def validate_batch(self, records):
        """Validate a batch of records.

        Returns (all_valid, results) where results is a list of
        (index, is_valid, errors) tuples for each record.
        """
        results = []
        all_valid = True
        for i, record in enumerate(records):
            is_valid, errors = self.validate(record)
            results.append((i, is_valid, errors))
            if not is_valid:
                all_valid = False
        return all_valid, results
