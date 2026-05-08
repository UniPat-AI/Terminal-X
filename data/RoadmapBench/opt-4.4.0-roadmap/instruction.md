# Black-Box Optimization Framework Development Roadmap

## Overview

This library is a Python framework for automated hyperparameter optimization, supporting both single-objective and multi-objective black-box optimization. It provides a variety of sampling algorithms (Tree-structured Parzen Estimator, Gaussian Process, CMA-ES, evolutionary algorithms) and is designed for extensibility through a modular sampler/pruner/storage architecture.

---

## Goals

Our primary goal for this release is to extend the Gaussian Process-based sampler (`GPSampler`) to support multi-objective optimization via the Expected Hypervolume Improvement (EHVI) acquisition function. This requires a new box decomposition module for partitioning non-dominated space, along with enhancements to the existing hypervolume computation infrastructure — specifically, a specialized 3D algorithm and a fast-path parameter for pre-validated Pareto fronts. Together, these form the backbone of the multi-objective GP pipeline.

In parallel, we plan to simplify and modernize the API surface of two major samplers. For the Tree-structured Parzen Estimator (TPE) sampler, the `consider_prior` parameter will be permanently fixed to `True` and all constructor arguments will transition to keyword-only. For the CMA-ES sampler, the `restart_strategy` and `inc_popsize` parameters — previously experimental — will be deprecated and their logic removed. Both changes include deprecation warnings with a scheduled removal version.

Additionally, we are introducing a `n_recent_trials` parameter to the timeline visualization, and fixing the crossover operators used in evolutionary multi-objective optimization (NSGA-II/III) — specifically correcting the VSBX crossover algorithm and adding input validation to SBX.

The following capabilities are planned for this release:

- **Target 1: Multi-Objective Gaussian Process Sampler** — Extend `GPSampler` to handle multiple objectives using log Expected Hypervolume Improvement
- **Target 2: Hypervolume Computation Improvements** — Add non-dominated box decomposition, specialized 3D hypervolume, and a `assume_pareto` fast path
- **Target 3: TPE Sampler Simplification** — Fix `consider_prior` to always `True` and make all constructor arguments keyword-only
- **Target 4: CMA-ES Sampler Simplification** — Deprecate `restart_strategy` and `inc_popsize` parameters
- **Target 5: Timeline Visualization Enhancement** — Add `n_recent_trials` parameter to `plot_timeline`
- **Target 6: Crossover Operator Improvements** — Fix VSBX crossover algorithm and add SBX eta validation

---

## Target 1: Multi-Objective Gaussian Process Sampler

The existing `GPSampler` only supports single-objective optimization. Users working on multi-objective problems (e.g., material design, experimental design with competing metrics) currently cannot leverage the superior speed and performance of Gaussian Process-based sampling. We plan to extend `GPSampler` to support multi-objective optimization via the log Expected Hypervolume Improvement (logEHVI) acquisition function.

After this change, users will be able to create a multi-objective study with `GPSampler` in exactly the same way as single-objective — just specify multiple directions:

```python
sampler = optuna.samplers.GPSampler()
study = optuna.create_study(directions=["minimize", "minimize"], sampler=sampler)
study.optimize(objective, n_trials=100)
```

However, constrained multi-objective optimization is not yet supported — using `GPSampler` with both `constraints_func` and multiple directions must raise a `ValueError`.

### Requirements

1. **`AcquisitionFunctionType.LOG_EHVI`** — Add a new enum member `LOG_EHVI = 4` to `optuna._gp.acqf.AcquisitionFunctionType`. This represents the log Expected Hypervolume Improvement acquisition function.

2. **`logehvi` function** — Add a function `logehvi(Y_post, box_lower, box_upper)` in `optuna._gp.acqf` that computes the log Expected Hypervolume Improvement:
   - `Y_post`: posterior sample tensor of shape `(..., n_qmc_samples, n_objectives)`
   - `box_lower`, `box_upper`: non-dominated box bounds tensors, each of shape `(n_boxes, n_objectives)`
   - Returns a tensor of shape `(...,)` containing log EHVI values
   - Must be differentiable (support autograd backward pass)

3. **`MultiObjectiveAcquisitionFunctionParams`** — Add a frozen dataclass in `optuna._gp.acqf` that extends `AcquisitionFunctionParams`:
   - Factory method `from_acqf_params(acqf_params_for_objectives, Y, n_qmc_samples, qmc_seed=None)`:
     - `acqf_params_for_objectives`: list of per-objective `AcquisitionFunctionParams`
     - `Y`: the full objective value matrix of shape `(n_trials, n_objectives)`
     - `n_qmc_samples`: number of quasi-Monte Carlo samples for EHVI estimation
     - `qmc_seed`: optional seed for reproducibility
   - The class must be a valid `AcquisitionFunctionParams` subtype so that `eval_acqf` can dispatch on it

4. **`eval_acqf` dispatch** — When `eval_acqf` receives a `MultiObjectiveAcquisitionFunctionParams`, it must return a log EHVI value. The output must be differentiable, finite for valid inputs, and have shape `x.shape[:-1]`.

5. **`GPSampler` multi-objective support** — In `optuna.samplers.GPSampler`:
   - Remove the restriction that raises an error for multi-objective studies
   - Support fitting separate GP models for each objective
   - Use the `LOG_EHVI` acquisition function type and `MultiObjectiveAcquisitionFunctionParams` for multi-objective studies
   - Raise `ValueError` if both `constraints_func` is set and multiple directions are specified (constrained multi-objective not supported)

6. **`_standardize_values` helper** — Extract the value standardization logic into a standalone function `_standardize_values(values)` in `optuna.samplers._gp.sampler` that normalizes a 2D array of objective values of shape `(n_trials, n_objectives)` for use in GP fitting. The function must handle infinite values gracefully.

---

## Target 2: Hypervolume Computation Improvements

The multi-objective GP pipeline (Target 1) requires efficient partitioning of non-dominated space into axis-aligned boxes for EHVI computation. Additionally, the general WFG hypervolume algorithm has Ω(N³) complexity for 3D, which is suboptimal. We plan to add a dedicated box decomposition module, a specialized 3D algorithm, and a fast-path parameter for pre-validated Pareto fronts.

After these changes, users can compute non-dominated box bounds for EHVI, and 3D hypervolume computations will be significantly faster. For example:

```python
from optuna._hypervolume import get_non_dominated_box_bounds, compute_hypervolume
box_lower, box_upper = get_non_dominated_box_bounds(loss_vals, ref_point)
hv = compute_hypervolume(pareto_solutions, ref_point, assume_pareto=True)
```

### Requirements

1. **`optuna._hypervolume.box_decomposition` module** — Create a new module `optuna/_hypervolume/box_decomposition.py` implementing non-dominated box decomposition based on the Lacour17 algorithm ("A Box Decomposition Algorithm to Compute the Hypervolume Indicator"):
   - **Public function `get_non_dominated_box_bounds(loss_vals, ref_point)`**:
     - Takes raw loss values and reference point as numpy arrays
     - Returns tuple `(box_lower_bounds, box_upper_bounds)` as numpy arrays
     - Issues a warning if `n_objectives > 4`
     - Asserts that all input values are finite (no inf or nan)
   - Export `get_non_dominated_box_bounds` from `optuna._hypervolume.__init__` (add to `__all__`)

2. **`_compute_3d` function** — Add `_compute_3d(sorted_pareto_sols, reference_point)` to `optuna._hypervolume.wfg`:
   - Specialized algorithm for 3D hypervolume computation, more efficient than the general WFG algorithm
   - `sorted_pareto_sols` must have shape `(N, 3)` and be sorted by first objective
   - `compute_hypervolume` must dispatch to `_compute_3d` when `reference_point.shape[0] == 3` instead of the general WFG algorithm

3. **`assume_pareto` parameter** — Add `assume_pareto: bool = False` parameter to `compute_hypervolume` in `optuna._hypervolume.wfg`:
   - When `False` (default): deduplicates and filters to Pareto front as before
   - When `True`: skips deduplication and Pareto filtering; sorts by first objective only. This is a speedup path for callers that already guarantee Pareto-optimality
   - The result must be identical regardless of `assume_pareto` when input is already a Pareto front

---

## Target 3: TPE Sampler Simplification

The `consider_prior` parameter in `TPESampler` was deprecated in a previous release and its behavior was found to cause issues when set to `False`. We plan to permanently fix `consider_prior` to `True`, removing it from the internal Parzen estimator parameters. Simultaneously, all positional arguments to `TPESampler.__init__` (from `consider_prior` through `seed`) will be transitioned to keyword-only, with a deprecation period.

After this change, `TPESampler(consider_prior=True)` still works (with a deprecation warning), but the parameter has no effect — the prior is always considered. Positional arguments like `TPESampler(True, 1.0)` will emit a `FutureWarning`.

### Requirements

1. **`_ParzenEstimatorParameters` changes** — In `optuna.samplers._tpe.parzen_estimator`:
   - Remove the `consider_prior` field from the `_ParzenEstimatorParameters` NamedTuple
   - Change `prior_weight` type from `float | None` to `float`
   - When `prior_weight` is negative, `_ParzenEstimator.__init__` must raise `ValueError` with a message containing `"A non-negative value must be specified for prior_weight"`
   - The prior must always be included in weight computation (previously conditional on `consider_prior`)
   - Categorical weight computation must handle edge cases where all weights in a row sum to zero without raising arithmetic errors

2. **`TPESampler.__init__` keyword-only** — In `optuna.samplers._tpe.sampler`:
   - All parameters from `consider_prior` through `seed` must become keyword-only
   - Passing these parameters positionally must emit a `FutureWarning` indicating this usage is deprecated
   - When `consider_prior` is explicitly passed (not default `True`): emit `FutureWarning` with a message stating it automatically falls back to `True` from the previous version onward

---

## Target 4: CMA-ES Sampler Simplification

The `restart_strategy` (`"ipop"` / `"bipop"`) and `inc_popsize` parameters in `CmaEsSampler` were previously experimental features. These have been migrated to OptunaHub for continued support. We plan to deprecate these parameters in the core library, removing all restart logic while maintaining the deprecation warning period.

After this change, passing `restart_strategy="ipop"` to `CmaEsSampler` will emit a `FutureWarning` stating the parameter falls back to `None` and will be supported in OptunaHub. All ipop/bipop restart logic is removed.

### Requirements

1. **Deprecation warnings** — In `CmaEsSampler.__init__`:
   - When `restart_strategy is not None` or `inc_popsize` is explicitly passed: emit `FutureWarning` stating that `restart_strategy` automatically falls back to `None` from this version onward, and that `restart_strategy` will be supported in OptunaHub
   - Remove the `warn_experimental_argument("restart_strategy")` call
   - Remove the `ValueError` for invalid `restart_strategy` values

2. **Remove restart logic** — Remove all ipop/bipop population restart logic from `sample_relative`:
   - The sampler must store the population size directly as `self._popsize`
   - The `_CmaEsAttrKeys` NamedTuple pattern must no longer be used (i.e., `sampler._attr_keys` should not exist); replace with a simpler attribute key scheme
   - All restart-related parameters and logic must be removed; the sampler should work correctly for basic single-population CMA-ES optimization

---

## Target 5: Timeline Visualization Enhancement

Users analyzing long optimization runs need a way to focus on recent trials without the clutter of the full history. We plan to add a `n_recent_trials` parameter to the `plot_timeline` function in both the Plotly and Matplotlib backends.

After this change, users can call `plot_timeline(study, n_recent_trials=50)` to see only the 50 most recent trials.

### Requirements

1. **`plot_timeline` Plotly backend** — In `optuna.visualization._timeline`:
   - Add `n_recent_trials: int | None = None` parameter to `plot_timeline`
   - Validation: if `n_recent_trials is not None and n_recent_trials <= 0`, raise `ValueError` with message `"n_recent_trials must be a positive integer or None."`
   - Pass `n_recent_trials` through to `_get_timeline_info`

2. **`_get_timeline_info`** — In `optuna.visualization._timeline`:
   - Add `n_recent_trials: int | None = None` parameter
   - After fetching all trials, if `n_recent_trials is not None`, slice to `trials[-n_recent_trials:]`

3. **`plot_timeline` Matplotlib backend** — In `optuna.visualization.matplotlib._timeline`:
   - Same `n_recent_trials` parameter and validation as the Plotly backend
   - Pass through to `_get_timeline_info`

---

## Target 6: Crossover Operator Improvements

The VSBX (Variable SBX) crossover operator used in NSGA-II/III has an incorrect implementation of the beta coefficient formulas, leading to division-by-zero edge cases and incorrect offspring generation. Additionally, the SBX crossover lacks input validation for its `eta` parameter. We plan to fix the VSBX algorithm and add validation to SBX.

After these changes, creating `SBXCrossover(eta=-1.0)` will raise a `ValueError`, and `VSBXCrossover` will accept new configuration parameters while producing correct offspring:

```python
from optuna.samplers.nsgaii._crossovers._sbx import SBXCrossover
from optuna.samplers.nsgaii._crossovers._vsbx import VSBXCrossover

# SBX now validates eta
SBXCrossover(eta=2.0)  # OK
# SBXCrossover(eta=-1.0)  # raises ValueError

# VSBX with corrected algorithm and new parameters
vsbx = VSBXCrossover(eta=2.0, uniform_crossover_prob=0.3, use_child_gene_prob=0.7)
```

### Requirements

1. **SBX eta validation** — In `optuna.samplers.nsgaii._crossovers._sbx.SBXCrossover.__init__`:
   - Add validation: if `eta is not None` and `eta < 0.0`, raise `ValueError` with message `"The value of \`eta\` must be greater than or equal to 0.0."`

2. **VSBXCrossover improvements** — In `optuna.samplers.nsgaii._crossovers._vsbx.VSBXCrossover`:
   - Add two new constructor parameters with defaults: `uniform_crossover_prob: float = 0.5` and `use_child_gene_prob: float = 0.5`
   - Validation: `eta < 0.0` raises `ValueError`; `uniform_crossover_prob` must be in `[0.0, 1.0]`; `use_child_gene_prob` must be in `(0.0, 1.0]`
   - Fix the beta coefficient computation in the `crossover` method so that offspring generation is correct. The corrected implementation must use appropriate numerical safeguards (epsilon protection) against division by zero
   - The crossover method must incorporate `uniform_crossover_prob` and `use_child_gene_prob` parameters in its offspring selection logic

---

## Completion Criteria

- All new classes, functions, and parameters importable from their documented paths
- `GPSampler` seamlessly supports both single-objective and multi-objective studies
- Existing single-objective `GPSampler` behavior remains unchanged
- `TPESampler` positional arguments emit `FutureWarning` but still work
- `CmaEsSampler` restart_strategy emits `FutureWarning` but constructor still accepts the parameter
- `plot_timeline` backward compatible (`n_recent_trials` defaults to `None`)
- SBX/VSBX crossover backward compatible for valid inputs
