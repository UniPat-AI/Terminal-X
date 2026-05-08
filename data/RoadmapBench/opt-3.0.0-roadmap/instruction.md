# Hyperparameter Optimization Framework Development Roadmap

## Overview

This library is an automatic hyperparameter optimization framework designed for machine learning and black-box optimization. It provides a define-by-run API for specifying search spaces, supports a variety of sampling algorithms (Bayesian, evolutionary, quasi-random), and includes built-in visualization and analysis utilities. The framework is currently evolving toward a unified, simplified type system and richer algorithmic capabilities for both single- and multi-objective optimization.

---

## Goals

Our primary goal for this release is to consolidate the distribution type system. The framework currently uses five separate distribution classes (`UniformDistribution`, `LogUniformDistribution`, `DiscreteUniformDistribution`, `IntUniformDistribution`, `IntLogUniformDistribution`), each with slightly different interfaces. We plan to replace them with two unified classes — `FloatDistribution` and `IntDistribution` — that subsume all existing behavior through a compact, consistent API. This architectural change simplifies the codebase and provides a foundation for future suggest-API simplification.

In parallel, we plan to expand the framework's algorithmic toolkit with two major additions. First, a Quasi-Monte Carlo sampler (`QMCSampler`) that generates low-discrepancy sequences for more uniform coverage of the search space, especially in high-dimensional problems. Second, a family of crossover operators for the NSGA-II multi-objective sampler, enabling it to perform well on continuous (floating-point) parameters — currently it only does uniform crossover, which limits performance on real-valued problems.

We also plan to add constrained optimization support to the default TPE sampler, allowing users to specify constraint functions that guide sampling toward feasible regions. Finally, the visualization module will be enhanced to support constraint-aware Pareto-front plots and multi-study comparison in optimization history plots.

The following capabilities are planned for this release:

- **Target 1: Unified Distribution Classes** — Replace five legacy distribution types with two unified classes
- **Target 2: Quasi-Monte Carlo Sampler** — Add a new sampler for low-discrepancy quasi-random search
- **Target 3: NSGA-II Crossover Operators** — Introduce pluggable crossover operators for multi-objective optimization
- **Target 4: TPE Constrained Optimization** — Add constraint-aware sampling to the default TPE algorithm
- **Target 5: Visualization Enhancements** — Support constraints in Pareto-front plots and multi-study optimization history

---

## Target 1: Unified Distribution Classes

The framework's search space is defined through distribution objects that specify the range and type of each parameter. Currently, five separate classes handle different combinations of float/int, linear/log, and continuous/discrete — each with its own constructor signature and slightly different behavior. This proliferation makes the API harder to learn and the codebase harder to maintain.

This target introduces two unified distribution classes that replace all five existing ones. A user who previously needed to choose between `UniformDistribution`, `LogUniformDistribution`, and `DiscreteUniformDistribution` can now use a single `FloatDistribution` with `log` and `step` flags. Similarly, `IntUniformDistribution` and `IntLogUniformDistribution` are unified into `IntDistribution`.

For example, `FloatDistribution(1e-5, 1.0, log=True)` replaces `LogUniformDistribution(1e-5, 1.0)`, and `IntDistribution(1, 100, step=2)` replaces `IntUniformDistribution(1, 100, step=2)`.

### Requirements

1. **`FloatDistribution`** — a new distribution class for continuous parameters, importable from `optuna.distributions`.
   - Constructor: `FloatDistribution(low: float, high: float, log: bool = False, step: Optional[float] = None)`
   - All four attributes (`low`, `high`, `log`, `step`) are stored as instance attributes. `low` and `high` are stored as `float`. `step` is stored as `float` when provided, or `None`.
   - Validation rules:
     - `low > high` raises `ValueError`
     - `log=True` with `step` not `None` raises `ValueError`
     - `log=True` with `low <= 0.0` raises `ValueError`
     - `step` provided and `step <= 0` raises `ValueError`
   - When `step` is provided, `high` is automatically adjusted downward so that `(high - low)` is divisible by `step`.
   - `single()` method returns `True` if the distribution contains only one possible value: when `step` is `None`, this means `low == high`; when `step` is set, it means `(high - low) < step`.
   - `_contains(param_value_in_internal_repr: float)` checks `low <= value <= high`, and if `step` is set, additionally checks that `(value - low) / step` is close to an integer (tolerance `1e-8`).
   - `_asdict()` returns a dict of all instance attributes (`{"low": ..., "high": ..., "log": ..., "step": ...}`).

2. **`IntDistribution`** — a new distribution class for integer parameters, importable from `optuna.distributions`.
   - Constructor: `IntDistribution(low: int, high: int, log: bool = False, step: int = 1)`
   - All four attributes (`low`, `high`, `log`, `step`) are stored as instance attributes. `low` and `high` are stored as `int`. `step` is stored as `int`.
   - Validation rules:
     - `low > high` raises `ValueError`
     - `log=True` with `step != 1` raises `ValueError`
     - `log=True` with `low < 1` raises `ValueError`
     - `step <= 0` raises `ValueError`
   - When `step` is provided, `high` is automatically adjusted downward so that `(high - low)` is divisible by `step`.
   - `single()` method returns `True` if `low == high`, or (when not `log`) if `(high - low) < step`.
   - `_contains(param_value_in_internal_repr: float)` checks `low <= value <= high` and `(value - low) % step == 0`.
   - `to_external_repr(param_value_in_internal_repr: float)` returns `int(param_value_in_internal_repr)`.
   - `to_internal_repr(param_value_in_external_repr: int)` returns `float(param_value_in_external_repr)`.
   - `_asdict()` returns a dict of all instance attributes (`{"low": ..., "high": ..., "log": ..., "step": ...}`).

3. **Backward compatibility** — The five existing distribution classes (`UniformDistribution`, `LogUniformDistribution`, `DiscreteUniformDistribution`, `IntUniformDistribution`, `IntLogUniformDistribution`) must continue to work, becoming subclasses of the new unified classes. They should emit `FutureWarning` on construction indicating they are deprecated.

---

## Target 2: Quasi-Monte Carlo Sampler

Random search is a common baseline for hyperparameter optimization, but purely random sampling can leave large regions of the search space unexplored, especially in high dimensions. Quasi-Monte Carlo (QMC) methods produce low-discrepancy sequences that fill the space more uniformly than pseudorandom numbers.

This target adds a `QMCSampler` that wraps scipy's QMC engines (Sobol' and Halton sequences) into the framework's sampler interface. Once available, users can drop it in wherever they previously used `RandomSampler`, with the expectation of better coverage and potentially faster convergence.

For example, a user can create `QMCSampler(qmc_type="sobol", scramble=True, seed=42)` and pass it to `create_study(sampler=...)`.

### Requirements

1. **`QMCSampler`** — a new sampler class importable from `optuna.samplers`.
   - Constructor (all keyword-only): `QMCSampler(*, qmc_type: str = "sobol", scramble: bool = False, seed: Optional[int] = None, independent_sampler: Optional[BaseSampler] = None, warn_asynchronous_seeding: bool = True, warn_independent_sampling: bool = True)`
   - `qmc_type` must be either `"sobol"` or `"halton"`; any other value raises `ValueError`.
   - When `seed` is `None`, it is auto-generated internally (stored as an `int`).
   - When `independent_sampler` is `None`, a `RandomSampler` is used as fallback. The independent sampler is stored as the instance attribute `_independent_sampler`.
   - `infer_relative_search_space(study, trial)`: determines the search space from the first completed or pruned trial. Returns an empty dict if no past trials exist (which forces the first trial to use independent sampling). `CategoricalDistribution` parameters are excluded from the relative search space.
   - `sample_relative(study, trial, search_space)`: generates the next point in the QMC sequence. Uses `scipy.stats.qmc.Sobol` or `scipy.stats.qmc.Halton` depending on `qmc_type`. Parameters in `search_space` are assigned to QMC dimensions in their dict iteration order. Each call advances the QMC engine by exactly one point (i.e., calls `.random(1)` on the underlying engine). Returns an empty dict when `search_space` is empty.
   - `sample_independent(study, trial, param_name, param_distribution)`: delegates to the independent sampler. Used for categorical parameters and any parameters not in the relative search space.
   - `after_trial(study, trial, state, values)`: delegates to the independent sampler.
   - `reseed_rng()`: reseeds only the independent sampler (does not reseed the QMC seed, preserving sequence consistency across parallel workers).
   - The sampler must produce a consistent, deterministic QMC sequence even when used across multiple workers on the same study.

---

## Target 3: NSGA-II Crossover Operators

NSGA-II is the framework's default multi-objective optimization algorithm. By default, it uses a simple uniform crossover that randomly swaps parameter values between two parents. While this works well for categorical parameters, it often underperforms on continuous (floating-point) parameters because it cannot exploit the geometric structure of the search space.

This target introduces a pluggable crossover system with six operators — each implementing a different strategy for combining parent solutions. Users can select any crossover when constructing `NSGAIISampler`, and the sampler will apply it during the reproduction step. Categorical parameters always use uniform crossover regardless of the selected operator.

For example, a user can create `NSGAIISampler(crossover=BLXAlphaCrossover())` to use BLX-alpha crossover for continuous parameters.

### Requirements

1. **`BaseCrossover`** — abstract base class for all crossover operators, importable from `optuna.samplers.nsgaii`.
   - Abstract property: `n_parents -> int` (number of parent solutions required)
   - Abstract method: `crossover(parents_params: np.ndarray, rng: np.random.RandomState, study: Study, search_space_bounds: np.ndarray) -> np.ndarray`
     - `parents_params` shape: `(n_parents, n_params)`
     - `search_space_bounds` shape: `(n_params, 2)` with `[low, high]` per parameter
     - Returns: `np.ndarray` of shape `(n_params,)` — one child solution as a 1-D array
     - Implementations should use `rng.rand()` (or `rng.rand(n)`) for uniform [0, 1) samples and `rng.normal()` (or `rng.normal(size=n)`) for Gaussian samples.

2. **`UniformCrossover(BaseCrossover)`** — importable from `optuna.samplers.nsgaii`.
   - `n_parents = 2`
   - Constructor: `UniformCrossover(swapping_prob: float = 0.5)`
   - Randomly swaps each parameter between the two parents with probability `swapping_prob`.

3. **`BLXAlphaCrossover(BaseCrossover)`** — importable from `optuna.samplers.nsgaii`.
   - `n_parents = 2`
   - Constructor: `BLXAlphaCrossover(alpha: float = 0.5)`
   - Samples the child uniformly from the interval `[min - alpha * d, max + alpha * d]` where `d = max - min` of the two parent values. The crossover operator itself does not clip; the sampler clips the child to search space bounds after crossover.

4. **`SBXCrossover(BaseCrossover)`** — importable from `optuna.samplers.nsgaii`.
   - `n_parents = 2`
   - Constructor: `SBXCrossover(eta: Optional[float] = None)`
   - When `eta` is `None`, it defaults to `2.0` for single-objective studies and `20.0` for multi-objective studies. This is determined at crossover time using `len(study.directions)`.

5. **`SPXCrossover(BaseCrossover)`** — importable from `optuna.samplers.nsgaii`.
   - `n_parents = 3`
   - Constructor: `SPXCrossover(epsilon: Optional[float] = None)`
   - When `epsilon` is `None`, it defaults to `sqrt(len(search_space) + 2)` at crossover time.

6. **`UNDXCrossover(BaseCrossover)`** — importable from `optuna.samplers.nsgaii`.
   - `n_parents = 3`
   - Constructor: `UNDXCrossover(sigma_xi: float = 0.5, sigma_eta: Optional[float] = None)`
   - When `sigma_eta` is `None`, it defaults to `0.35 / sqrt(n_params)` at crossover time.

7. **`VSBXCrossover(BaseCrossover)`** — importable from `optuna.samplers.nsgaii`.
   - `n_parents = 2`
   - Constructor: `VSBXCrossover(eta: Optional[float] = None)`
   - Same `eta` default logic as `SBXCrossover`.

8. **`NSGAIISampler` integration** — The existing `NSGAIISampler` constructor gains a new keyword-only parameter:
   - `crossover: Optional[BaseCrossover] = None`
   - When `None`, defaults to `UniformCrossover(swapping_prob)`.
   - The constructor validates that `crossover` is a `BaseCrossover` instance and that `population_size >= crossover.n_parents`.

9. **Categorical crossover helper** — The uniform crossover logic for categorical parameters should be extracted into a module-level function in `optuna/samplers/nsgaii/_crossover.py`:
   - `_inlined_categorical_uniform_crossover(parents_params: np.ndarray, rng: np.random.RandomState, swapping_prob: float, search_space: Dict[str, BaseDistribution]) -> np.ndarray`
   - Returns a 1-D array of chosen categorical values (one per parameter).

---

## Target 4: TPE Constrained Optimization

Tree-structured Parzen Estimator (TPE) is the framework's default sampling algorithm. Until now, it has not supported constrained optimization — users could not specify constraints on their objective functions that should influence sampling decisions. In multi-objective scenarios, constrained optimization is critical for guiding the search toward feasible regions.

This target adds a `constraints_func` parameter to `TPESampler` that evaluates constraint satisfaction after each trial and adjusts the sampler's internal ranking to prioritize feasible solutions.

For example, a user can define `constraints_func=lambda trial: [trial.values[0] - 0.5]` to penalize trials where the first objective exceeds `0.5`, and pass it to `TPESampler(constraints_func=...)`.

### Requirements

1. **`TPESampler` constructor change** — A new keyword-only parameter:
   - `constraints_func: Optional[Callable[[FrozenTrial], Sequence[float]]] = None`
   - The callable receives a `FrozenTrial` and returns a sequence of float values. Each value `<= 0` indicates the corresponding constraint is satisfied; each value `> 0` indicates a violation.
   - A trial is feasible if and only if all returned constraint values are `<= 0`.
   - This parameter is an experimental feature; raise `optuna.exceptions.ExperimentalWarning` when it is set to a non-`None` value.

2. **Constraint evaluation** — After each completed or pruned trial, the sampler calls `constraints_func` and stores the result as a tuple in the trial's system attributes. Define a module-level constant `_CONSTRAINTS_KEY = "constraints"` in `optuna/samplers/_base.py` and use it as the storage key.
   - If any returned constraint value is `NaN`, a `ValueError` is raised.
   - This evaluation happens in the `after_trial` method.

3. **Constraint-aware sampling** — When constraints are enabled:
   - The sampler must prioritize feasible trials (all constraint values ≤ 0) over infeasible ones when deciding which regions of the search space to explore.
   - Trials that have not been evaluated by the constraint function are treated as maximally infeasible.
   - Among infeasible trials, those with smaller total constraint violation should be preferred.

---

## Target 5: Visualization Enhancements

The framework's visualization module provides both Plotly and Matplotlib backends for analyzing optimization results. Two enhancements expand its analytical capabilities.

### Requirements

1. **Constraint-aware Pareto-front plots** — `plot_pareto_front` (both Plotly and Matplotlib backends) gains a new keyword argument:
   - `constraints_func: Optional[Callable[[FrozenTrial], Sequence[float]]] = None`
   - When provided, trials are partitioned into feasible and infeasible based on the constraint function's output (same semantics as in Target 4). The plot visually distinguishes feasible trials from infeasible ones.
   - This parameter is an experimental feature; raise `optuna.exceptions.ExperimentalWarning` when it is set to a non-`None` value.
   - The internal `_get_pareto_front_info` function should accept and propagate this parameter. It returns a `_ParetoFrontInfo` NamedTuple defined in `optuna/visualization/_pareto_front.py` with the following fields (in order): `n_targets`, `target_names`, `best_trials_with_values`, `non_best_trials_with_values`, `infeasible_trials_with_values`, `axis_order`, `include_dominated_trials`, `has_constraints_func`. When `constraints_func` is provided, `has_constraints_func` is `True` and infeasible trials are placed in `infeasible_trials_with_values` instead of the best/non-best lists.

2. **Multi-study optimization history** — `plot_optimization_history` (both Plotly and Matplotlib backends) can now accept a sequence of studies in addition to a single study:
   - The first positional argument can be either a single `Study` or a `Sequence[Study]`.
   - A new `error_bar: bool = False` keyword argument controls whether to display error bars (showing variance across studies when multiple studies with the same settings are provided).
   - When a sequence of studies is passed, each study's optimization history is plotted as a separate trace/line for comparison.
   - Internally, implement `_get_optimization_history_info_list(study_or_studies, target, target_name, error_bar)` in `optuna/visualization/_optimization_history.py` returning a `List[_OptimizationHistoryInfo]`. Define the following data structures:
     - `_ValuesInfo(values: List[float], stds: Optional[List[float]], label: str)` — holds values and optional standard deviations for a trace.
     - `_OptimizationHistoryInfo(trial_numbers: List[int], values_info: _ValuesInfo, best_values_info: _ValuesInfo)` — holds one study's (or aggregated) optimization data.
   - When `error_bar=False` and multiple studies are passed, return one `_OptimizationHistoryInfo` per study. Each trace label uses the format `"{target_name} of {study.study_name}"` for values and `"Best Value of {study.study_name}"` for best values. `stds` is `None`.
   - When `error_bar=True`, aggregate across studies: return a single `_OptimizationHistoryInfo` with `values` as the per-trial-number mean and `stds` as the per-trial-number standard deviation.
   - When `target` is not `None` and `target_name` equals the default value `"Objective Value"`, emit a `UserWarning` advising the user to set `target_name` explicitly, since the default name may be misleading when a custom target function is used. This warning must be emitted both for a single study and for a list of studies.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Existing distribution classes (`UniformDistribution`, `LogUniformDistribution`, `DiscreteUniformDistribution`, `IntUniformDistribution`, `IntLogUniformDistribution`) continue to function as deprecated subclasses
- `QMCSampler`, all crossover operators, and constrained TPE integrate correctly with the existing `Study.optimize` workflow
- Visualization functions accept the new parameters without breaking existing usage
- Backward compatibility maintained for all existing public APIs
