The timestamp validation in `audit-lineage` is too strict: it rejects experiments whose timestamps are exactly equal to their parent's timestamp. When experiments are spawned immediately after their parent, second-level precision often makes them share the same timestamp. Only flag timestamps where the child is strictly *before* the parent -- equal timestamps should be allowed.

The same overly-strict timestamp logic also exists in `generate-report`'s lineage validation path. Fix it there as well.

Separately, add two new fields to the `audit-lineage` result (when the lineage is valid): `"experiment_depths"` -- a map from experiment ID to its integer depth in the DAG (roots at depth 1) -- and `"max_width"` -- the maximum number of experiments at any single depth level.
