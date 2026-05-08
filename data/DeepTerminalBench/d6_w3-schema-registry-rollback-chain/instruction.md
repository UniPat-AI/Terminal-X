The schema registry in this project has a regression: valid schema upgrades are rejected in some cases, while incompatible upgrades can still slip through. It also normalizes payloads incorrectly and negotiates the wrong server schema for older gRPC clients.

Fix the existing implementation so that schema evolution and runtime negotiation are safe for mixed-version clients.

Requirements:

1. Keep the current public entry points and CLI commands working (`check`, `normalize`, `negotiate`), but correct their behavior.

2. Schema compatibility decisions used by registration and negotiation must validate the transition from the previous schema to the candidate schema.
A transition is valid only when all of the following hold:
- A logical field cannot change type across versions.
- Field rename is allowed only if the new canonical field includes the old name in `aliases`.
- A schema that maps one logical key to multiple canonical fields (for example, conflicting alias reuse) is invalid.
- Removing a field is allowed only when that field was optional and marked `deprecated` in the previous schema.
- Adding a required field is allowed only if that field provides a non-null `default`.
- Historical schema files may still include versions that are not pairwise compatible with each other; do not reject startup loading only because old versions conflict. Apply transition validation when accepting a newly registered version and when selecting a runtime schema for a client.

3. Payload normalization must work against the target schema as follows:
- Accept either canonical field names or alias names from incoming payloads.
- Produce canonical field names in the normalized output.
- Ignore unknown payload keys that are not defined by the target schema (including aliases).
- Fill missing fields from schema `default` values when available.
- After alias mapping and default filling, fail if any required field is still missing.
- If both canonical and alias keys are provided for the same logical field with different values, fail normalization.
- If both canonical and alias keys are provided with the same value, normalization should succeed and keep only the canonical key in output.
- Treat `null` as a provided value, not as a missing field, and still apply type validation rules.

4. gRPC-side version negotiation must support rollback instead of blindly choosing the latest schema.
- Schema versions are positive integers, and newer means numerically larger.
- If the exact client version is registered, use it as the client baseline; otherwise use the nearest lower registered version as baseline.
- A target version is negotiable only if it is reachable from the baseline through a migration path of one or more registered versions in strictly increasing version order, where every hop satisfies the transition rules above.
- Return the highest reachable version.
- If no compatible schema exists, return the existing no-compatible-schema error.
- If there is neither an exact match nor a lower registered version for the client version, return the existing no-compatible-schema error.

5. The shipped schema definitions under `/app/schemas` must represent a valid adjacent forward evolution chain for `user_v1.json -> user_v2.json -> user_v3.json` under the same compatibility rules above (`v1 -> v2` and `v2 -> v3`).

6. Enforce field type contracts consistently in transition checks and payload normalization.
- Supported field types for this task are `string`, `int`, and `bool`.
- A schema transition must fail if any candidate field uses an unsupported type.
- A schema transition must fail if a field has a `default` value that does not match the field type.
- During normalization, each emitted field value (including values filled from defaults) must match the target field type; otherwise normalization fails.

Deliver the fix as code changes in this repository. Do not replace the project with a new implementation.
