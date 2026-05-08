Code review found a correctness bug in RCM reordering and identified a missing solver that should be available.

1. **RCM reordering is broken for disconnected matrices.** On matrices whose graph has multiple connected components, the current reordering only reduces bandwidth for the first component and leaves later components effectively in their original order. RCM should handle disconnected graphs consistently:

   - Handle each connected component independently.
   - Within each component, choose the same kind of pseudo-peripheral start and degree-ordered traversal used for connected matrices.
   - Reverse each component's Cuthill-McKee ordering independently before concatenating into the final permutation.
   - Components are ordered by their smallest node index (the component containing the lowest-index node comes first in the permutation).

2. **Add GMRES(m) restarted solver.** Implement the restarted Generalized Minimal Residual method as `--solver gmres`. Add a `--restart <m>` parameter (default 30) controlling the Krylov subspace dimension before restart.

   - On restart, use the current approximate solution as the new initial guess and recompute the residual.
   - Convergence check: after each Krylov step, check the current relative residual estimate against `tol`; when it is below tolerance, return the updated solution.
   - `--history` prints one line per inner iteration across all restart cycles, with globally sequential iteration numbering starting at 1.
   - The `iterations` count in the output is the total number of Krylov steps across all restarts.
   - True residual reporting and the `converged` field work identically to CG and BiCGSTAB (true residual recomputed after the solver returns).
   - All existing preconditioners (none, jacobi, ssor, ic0) must be accepted and applied for GMRES.
   - If `--restart` value is less than 1, print `error: invalid restart value` to stderr and exit non-zero with no stdout.
   - If `--restart` is given without `--solver gmres`, print `error: --restart requires --solver gmres` to stderr and exit non-zero with no stdout.

All existing output for CG, BiCGSTAB, analyze, and generator modes must remain exactly the same.
