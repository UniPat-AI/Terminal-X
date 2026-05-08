Add a `deps` command for dependency analysis.

`buildctl deps --config pipeline.toml TARGET` outputs JSON with fields `target` (string), `direct_deps` (sorted array of direct dependency names), `transitive_deps` (sorted array of all transitive dependency names), and `reverse_deps` (sorted array of all targets that directly or transitively depend on this one).

`buildctl deps --config pipeline.toml --why A B` outputs JSON with fields `from`, `to`, and `paths` -- all distinct dependency paths from A to B, each as an array of target names. Paths are sorted shortest-first, then lexicographically. If A does not depend on B, `paths` is an empty array.

`buildctl deps --config pipeline.toml --affected FILE [FILE...]` outputs JSON with field `rebuild_order` -- the list of targets that must be rebuilt because one of the given files appears in their `inputs` array (exact string match), or because they transitively depend on such a target. The list is in topological order (dependencies before dependents). Each entry is an object with `target` (name) and `direct` (boolean -- true if the target's own inputs include an affected file, false if only transitively affected through a dependency). If none of the given files appear in any target's inputs, `rebuild_order` is an empty array.

Adding `--plan` to `--affected` changes the output: instead of `rebuild_order`, output `rebuild_plan` -- an array of arrays (layers). Each layer is a set of targets whose affected dependencies all appear in earlier layers, meaning the targets within a layer can rebuild in parallel. Layer 0 contains affected targets with no affected dependencies. Targets within each layer are sorted alphabetically. The `direct` boolean is still present in each entry.

Exit 1 with a JSON `error` field if a named target doesn't exist (for basic deps and --why). For --affected, unknown files are silently ignored (they simply don't match any target).
