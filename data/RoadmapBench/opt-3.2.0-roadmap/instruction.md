# Hyperparameter Optimization Framework Development Roadmap

## Overview

This library is a framework for automatic hyperparameter optimization, providing a define-by-run API for search space specification, efficient sampling algorithms (TPE, CMA-ES, NSGA-II), trial pruning, and visualization tools. Its development is focused on expanding algorithmic capabilities, improving usability for diverse optimization scenarios, and providing tools that help users make better decisions about when and how to optimize.

---

## Goals

Our primary goal for this release is to introduce an **automatic termination mechanism** — a new subsystem that quantitatively estimates the remaining room for optimization improvement and can automatically stop the optimization process when further trials are unlikely to yield meaningful gains. This addresses a longstanding pain point: users often struggle to determine an appropriate number of trials, wasting computational resources on optimization that has already converged. The terminator module will include improvement evaluators (based on Gaussian process regret bounds), error evaluators (based on cross-validation variance), a termination decision engine, and a callback that integrates with the existing `study.optimize()` loop.

In parallel, we plan to add a **many-objective optimization sampler** (NSGA-III) that handles four or more objectives more effectively than the existing NSGA-II by using reference-point-based selection to maintain diversity across the Pareto front. We will also introduce **three new visualization functions** — a rank plot for understanding parameter–objective relationships, a timeline plot for monitoring trial lifecycles, and a terminator improvement plot that visualizes the convergence signal from the terminator module. Finally, the existing CMA-ES sampler will gain a **BI-population restart strategy** as an alternative to the current IPOP strategy.

The following capabilities are planned for this release:

- **Target 1: Automatic Optimization Terminator** — A new module that estimates optimization progress and automatically stops when further improvement is unlikely
- **Target 2: NSGA-III Many-Objective Sampler** — A reference-point-based multi-objective sampler for problems with four or more objectives
- **Target 3: New Visualization Functions** — Rank plot, timeline plot, and terminator improvement plot
- **Target 4: BI-population CMA-ES Restart Strategy** — An alternative restart strategy for the CMA-ES sampler that helps escape local optima

---

## Target 1: Automatic Optimization Terminator

### Background

Users of hyperparameter optimization frameworks frequently face the question: "How many trials should I run?" Setting `n_trials` too low risks missing the optimum, while setting it too high wastes compute. We plan to build an automatic termination system that uses a probabilistic model to estimate the gap between the current best solution and the theoretical optimum (the "regret bound"), compares it against the inherent statistical noise in the objective function (e.g., cross-validation variance), and stops when the estimated improvement potential drops below the noise floor.

The module provides a layered architecture: base classes for extensibility, concrete evaluators for common scenarios, a decision engine that combines them, and a callback adapter for seamless integration with `study.optimize()`. A typical usage pattern: during each trial, report cross-validation scores; attach a `TerminatorCallback` to the study; the callback queries the `Terminator` after each completed trial and stops the study if further optimization is unlikely to help.

### Requirements

1. **Module structure**: Create a new package `optuna/terminator/` with a public API importable from `optuna.terminator`. The package must export the following names: `Terminator`, `BaseTerminator`, `TerminatorCallback`, `BaseErrorEvaluator`, `CrossValidationErrorEvaluator`, `StaticErrorEvaluator`, `report_cross_validation_scores`, `BaseImprovementEvaluator`, `RegretBoundEvaluator`.

2. **`BaseTerminator`** (abstract base class in `optuna.terminator`):
   - Has one abstract method: `should_terminate(study: Study) -> bool`.

3. **`Terminator`** (concrete class, inherits `BaseTerminator`):
   - Constructor parameters: `improvement_evaluator` (optional `BaseImprovementEvaluator`, defaults to `RegretBoundEvaluator()`), `error_evaluator` (optional `BaseErrorEvaluator`, defaults to `CrossValidationErrorEvaluator()`), `min_n_trials` (int, defaults to `20`).
   - Raises `ValueError` if `min_n_trials` is not positive (i.e., `<= 0`).
   - `should_terminate(study)` returns `False` if fewer than `min_n_trials` completed trials exist. Otherwise, returns `True` if the estimated regret bound (from the improvement evaluator) is **strictly less than** the error (from the error evaluator); returns `False` otherwise (including when they are equal).

4. **`TerminatorCallback`** (in `optuna.terminator`):
   - Constructor parameter: `terminator` (optional `BaseTerminator`, defaults to a `Terminator()` instance).
   - Callable with signature `__call__(study: Study, trial: FrozenTrial) -> None`.
   - When `should_terminate` returns `True`, calls `study.stop()` to halt the optimization loop.

5. **Error evaluators** (implemented in `optuna/terminator/erroreval.py`, re-exported from `optuna.terminator`):
   - **`BaseErrorEvaluator`** — abstract base class with `evaluate(trials: list[FrozenTrial], study_direction: StudyDirection) -> float`.
   - **`CrossValidationErrorEvaluator`** — evaluates the statistical error of the best trial based on reported cross-validation scores. Finds the best trial (min value for minimize, max for maximize), retrieves its CV scores (stored under system attr key `"terminator:cv_scores"`), and computes `sqrt(scale * var(scores))` where `var` denotes the population variance (`numpy.var` with `ddof=0`), `scale = 1/k + 1/(k-1)`, and `k` is the number of CV folds. Raises `ValueError` if no CV scores have been reported.
   - **`StaticErrorEvaluator`** — constructor takes a `constant: float`; `evaluate()` always returns that constant.
   - **`report_cross_validation_scores(trial: Trial, scores: list[float])`** — stores the scores as a trial system attribute under the key `"terminator:cv_scores"`. Raises `ValueError` if `len(scores) <= 1`.
   - The module must define a module-level constant `_CROSS_VALIDATION_SCORES_KEY = "terminator:cv_scores"`.

6. **Improvement evaluators** (in `optuna.terminator`):
   - **`BaseImprovementEvaluator`** — abstract base class with `evaluate(trials: list[FrozenTrial], study_direction: StudyDirection) -> float`.
   - **`RegretBoundEvaluator`** — estimates the upper bound on regret using a Gaussian process model. Constructor parameters: `gp` (optional `BaseGaussianProcess`, defaults to a BoTorch-based GP), `top_trials_ratio` (float, default `0.5`), `min_n_trials` (int, default `20`), `min_lcb_n_additional_samples` (int, default `2000`). The class must expose a `get_preprocessing() -> BasePreprocessing` method that returns the preprocessing pipeline applied to trials before GP fitting (this allows subclassing or test mocking). The `evaluate` method internally calls `get_preprocessing()` to obtain the pipeline, then computes the regret bound as `ucb - lcb` where UCB and LCB are confidence bounds from the GP model. Raises `ValueError` if no completed trials exist or if the intersection search space is empty.

7. **Gaussian process base** (in `optuna.terminator.improvement.gp.base`):
   - **`BaseGaussianProcess`** — abstract base class with `fit(trials)` and `predict_mean_std(trials) -> (np.ndarray, np.ndarray)` methods.
   - **`_get_beta(n_params: int, n_trials: int) -> float`** — computes the confidence bound scaling factor used by the regret bound evaluator.

8. **Preprocessing pipeline** (internal, in `optuna.terminator.improvement._preprocessing`):
   - Base class `BasePreprocessing` with `apply(trials, study_direction) -> list[FrozenTrial]`.
   - Concrete steps: `PreprocessingPipeline`, `NullPreprocessing`, `SelectTopTrials`, `UnscaleLog`, `ToMinimize`, `OneToHot`, `AddRandomInputs`. Each transforms a list of trials.
   - `SelectTopTrials(top_trials_ratio, min_n_trials)` — filters and sorts trials, keeping the top fraction (at least `min_n_trials`).
   - `UnscaleLog` — converts log-scaled distributions to linear by applying `log()` to parameter values and bounds.
   - `ToMinimize` — negates values for maximize direction.
   - `OneToHot` — converts categorical parameters to one-hot encoding: each choice becomes a column named `i{choice_idx}_{param_name}` with `FloatDistribution(0, 1)`; non-categorical parameters are renamed with an `"i0_"` prefix (i.e., `i0_{param_name}`).
   - `AddRandomInputs(n_additional_trials, dummy_value=nan)` — appends random trials sampled uniformly from the search space bounds.

9. **Search space public API**: Create a new package `optuna/search_space/` that re-exports `intersection_search_space` and `IntersectionSearchSpace` (previously only available under `optuna.samplers._search_space`). These must be importable from `optuna.search_space`. The function signature for `intersection_search_space` accepts `trials` (list of FrozenTrial), `ordered_dict` (bool, default False), and `include_pruned` (bool, default False).

---

## Target 2: NSGA-III Many-Objective Sampler

### Background

The existing NSGA-II sampler works well for 2–3 objectives but suffers from biased selection when the objective dimensionality exceeds four — solutions tend to cluster near the axes of the objective space rather than spreading across the entire Pareto front. NSGA-III addresses this by using reference points to guide the selection process: after non-dominated sorting, individuals on the borderline front are selected based on their proximity to under-represented reference points, producing a more uniform distribution across the Pareto front.

After creating the sampler, a user can run multi-objective optimization as:
```python
sampler = NSGAIIISampler(population_size=50, dividing_parameter=4)
study = create_study(directions=["minimize", "maximize"], sampler=sampler)
study.optimize(objective, n_trials=200)
```

### Requirements

1. **`NSGAIIISampler`** (importable from `optuna.samplers`):
   - Inherits from `BaseSampler`.
   - Constructor parameters:
     - `population_size` (int, default `50`) — must be `>= 2`, must be an integer; raises `ValueError` if `< 2`, `TypeError` if not int.
     - `mutation_prob` (float or None, default `None`) — if not None, must be in `[0.0, 1.0]`; raises `ValueError` otherwise. When `None`, defaults to `1.0 / max(1.0, n_params)` during sampling.
     - `crossover` (`BaseCrossover` or None, default `None`) — defaults to `UniformCrossover(swapping_prob)`. Raises `ValueError` if not a `BaseCrossover` instance. Also raises `ValueError` if `population_size < crossover.n_parents`.
     - `crossover_prob` (float, default `0.9`) — must be in `[0.0, 1.0]`.
     - `swapping_prob` (float, default `0.5`) — must be in `[0.0, 1.0]`.
     - `seed` (int or None, default `None`).
     - `constraints_func` (callable or None, default `None`) — takes a `FrozenTrial`, returns a sequence of floats representing constraint values.
     - `reference_points` (`numpy.ndarray` or None, default `None`) — a 2D array where columns correspond to objectives. When `None`, default uniformly spread reference points are generated using the `dividing_parameter`. When provided, the number of columns must equal the number of study objectives; raises `ValueError` otherwise.
     - `dividing_parameter` (int, default `3`) — controls the density of default reference points. Only used when `reference_points` is `None`.
   - Methods: `infer_relative_search_space`, `sample_relative`, `sample_independent`, `reseed_rng`, `after_trial` — following the `BaseSampler` interface.
   - Uses generation-based population management with system attribute keys prefixed `"nsga3:"`. The module must define three constants, all importable from `optuna.samplers._nsgaiii`: `_GENERATION_KEY = "nsga3:generation"`, `_POPULATION_CACHE_KEY_PREFIX = "nsga3:population"`, and `_COEF = 3` (used by `_filter_inf`). These follow the same naming convention as NSGA-II's `"nsga2:"` prefix. Population cache entries are stored as `(generation_int, List[trial_number])` tuples in study system attrs, keyed by `_POPULATION_CACHE_KEY_PREFIX`.

2. **Internal helper functions** (in `optuna.samplers._nsgaiii`):
   - `_generate_default_reference_point(n_objectives, dividing_parameter=3)` — generates uniformly spread reference points on a hyperplane using combinations with replacement. Returns `ndarray` of shape `(C(n_objectives + dividing_parameter - 1, dividing_parameter), n_objectives)`.
   - `_filter_inf(population)` — replaces `+inf` and `-inf` in objective values with finite values based on the nadir/ideal points plus/minus a coefficient (`_COEF = 3`) times the range.
   - `_normalize_objective_values(objective_matrix)` — normalizes using extreme points and intercepts, following NSGA-III (Deb & Jain 2014). Uses ASF (Achievement Scalarizing Function) to find extreme points on each objective axis, then computes hyperplane intercepts. Each dimension is normalized as `(x - z_min) / intercept` where `z_min` is the ideal point value for that dimension.
   - `_associate_individuals_with_reference_points(objective_matrix, reference_points)` — returns `(closest_reference_points, distance_reference_points)` arrays.
   - `_preserve_niche_individuals(target_population_size, elite_population_num, population, closest_reference_points, distance_reference_points, rng)` — selects individuals from the borderline front using niche-count-based selection. Raises `ValueError` if the number of individuals in the population (borderline front) is insufficient to fill the remaining slots (`target_population_size - elite_population_num`).

---

## Target 3: New Visualization Functions

### Background

Effective visualization of optimization results helps users understand parameter landscapes, monitor optimization progress, and make informed decisions. This target introduces three new plot functions that complement the existing visualization suite, each available in both Plotly and Matplotlib backends.

### Requirements

1. **`plot_rank`** — visualizes parameter relationships with color indicating the rank of the target value.
   - Importable from `optuna.visualization` (Plotly) and `optuna.visualization.matplotlib` (Matplotlib).
   - Implementation should be in `optuna/visualization/_rank.py`.
   - Signature: `plot_rank(study, params=None, *, target=None, target_name="Objective Value")`.
     - `study`: a Study object.
     - `params`: list of parameter names to visualize (default: all parameters). Raises `ValueError` if a specified parameter does not exist in the study.
     - `target`: optional callable `(FrozenTrial) -> float` for custom target values. Required for multi-objective studies; raises `ValueError` if the study is multi-objective and `target` is not provided.
     - `target_name`: label for the color bar (default `"Objective Value"`).
   - Returns a `plotly.graph_objs.Figure` (Plotly) or `matplotlib.axes.Axes` (Matplotlib).
   - When exactly 2 parameters are specified, produces a single scatter plot. When more than 2 parameters are specified, produces a matrix of scatter plots (one for each pair).
   - Points are colored by rank (using the `RdYlBu_r` colormap), with ties averaged.
   - Only completed trials are plotted; trials missing specified parameters are excluded.
   - **Internal data structures** (in `optuna/visualization/_rank.py`):
     - `_AxisInfo(name: str, range: Tuple[float, float], is_log: bool, is_cat: bool)` — describes a single parameter axis. `range` is computed with 5% padding: for numeric parameters `(min - span*0.05, max + span*0.05)` where `span = max - min`; for log-scale parameters, padding is computed in log space; for categorical parameters, values are mapped to integers `0..n-1` and range is `(-0.05*(n-1), (n-1)+0.05*(n-1))`.
     - `_RankSubplotInfo(xaxis: _AxisInfo, yaxis: _AxisInfo, xs: List, ys: List, trials: List[FrozenTrial], zs: np.ndarray, color_idxs: np.ndarray)` — data for one subplot.
     - `_RankPlotInfo(params: List[str], sub_plot_infos: List[List[Optional[_RankSubplotInfo]]], target_name: str, zs: np.ndarray, color_idxs: np.ndarray, has_custom_target: bool)` — overall rank plot data. `sub_plot_infos` is a matrix: for 2 params it is `[[subplot]]`, for N params it is `N x N`. `has_custom_target` is `True` when a custom `target` function was provided.
     - `_get_rank_info(study, params, target, target_name) -> _RankPlotInfo` — extracts the data needed for rank plotting.
     - `_get_order_with_same_order_averaging(values: np.ndarray) -> np.ndarray` — computes ranks with ties averaged. Ranks are 0-based.
     - `color_idxs` is computed as `rank / (n - 1)` where `rank` is from `_get_order_with_same_order_averaging` and `n` is the total number of trials used for ranking. Subplot-level `color_idxs` are sliced from the global ranking.
     - **Global vs. subplot scoping**: The global ranking (zs, color_idxs) includes **all** completed trials, even those missing some of the specified parameters. Each subplot's xs/ys/trials/zs/color_idxs is then filtered to only the trials possessing **both** of that subplot's parameters (with color_idxs sliced from the global array). If fewer than 2 trials have both parameters, the subplot's data lists are empty (`xs=[], ys=[], trials=[]`).
     - **N×N matrix diagonals**: For more than 2 parameters, all N×N entries (including the diagonal where x_param == y_param) are populated with subplot data.
     - **Categorical parameter values**: xs/ys for categorical parameters store the **original category values** (strings, numbers, or None), not integer indices. Integer-based indices are used only for axis range computation.
     - **Numeric categoricals**: A `CategoricalDistribution` whose parameter values are all numeric (int or float, not bool) is treated as a **numeric** axis (`is_cat=False`), with `range` computed from the actual numeric values using the standard 5% padding formula.
     - `_get_rank_info` should raise `ValueError` if the study is multi-objective and `target` is `None`.

2. **`plot_timeline`** — visualizes the lifecycle of each trial as horizontal bars.
   - Importable from `optuna.visualization` (Plotly) and `optuna.visualization.matplotlib` (Matplotlib).
   - Implementation should be in `optuna/visualization/_timeline.py`.
   - Signature: `plot_timeline(study)`.
   - Returns a `plotly.graph_objs.Figure` (Plotly) or `matplotlib.axes.Axes` (Matplotlib).
   - Each trial is a horizontal bar from `datetime_start` to `datetime_complete`, colored by `TrialState` (COMPLETE=blue, FAIL=red, PRUNED=orange, RUNNING=green, WAITING=gray).
   - The x-axis is datetime, y-axis is trial number.
   - Logs a warning if a trial has `datetime_complete < datetime_start`.
   - A legend is always drawn, even if all trials have the same state.
   - **Internal data structures** (in `optuna/visualization/_timeline.py`):
     - `_get_timeline_info(study)` — returns an object with a `bars` attribute (list). Each bar object has fields: `number` (int, trial number), `state` (`TrialState`), `hovertext` (str, hover tooltip text), `start` (`datetime.datetime`, from `datetime_start`), `complete` (`datetime.datetime`, from `datetime_complete`). All trials are included regardless of state. For trials missing `datetime_complete`, use `datetime.datetime.now()` as the fallback; for trials missing `datetime_start`, use the (possibly defaulted) `complete` value as the fallback.

3. **`plot_terminator_improvement`** — visualizes the estimated room for optimization improvement over trials.
   - Importable from `optuna.visualization` (Plotly) and `optuna.visualization.matplotlib` (Matplotlib).
   - Implementation should be in `optuna/visualization/_terminator_improvement.py`.
   - Signature: `plot_terminator_improvement(study, plot_error=False, improvement_evaluator=None, error_evaluator=None, min_n_trials=20)`.
     - `plot_error`: if `True`, also plots the error from the error evaluator.
     - `improvement_evaluator`: defaults to `RegretBoundEvaluator()`.
     - `error_evaluator`: defaults to `CrossValidationErrorEvaluator()`.
     - `min_n_trials`: improvements for trials below this count are drawn with lighter opacity (`0.25`).
   - Raises `ValueError` if the study is multi-objective.
   - Returns a `plotly.graph_objs.Figure` (Plotly) or `matplotlib.axes.Axes` (Matplotlib).
   - Only COMPLETE trials participate in improvement computation; FAIL, PRUNED, and other non-complete trials are skipped (their trial numbers do not appear in the output).
   - **Internal data structures** (in `optuna/visualization/_terminator_improvement.py`):
     - `_ImprovementInfo(trial_numbers: List[int], improvements: List[float], errors: Optional[List[float]])` — holds the computed improvement data. `errors` is `None` when `plot_error=False` or when no error values were actually computed (e.g., empty study with no completed trials); otherwise a list of float values corresponding to each trial.
     - `_get_improvement_info(study, plot_error=False, improvement_evaluator=None, error_evaluator=None) -> _ImprovementInfo` — extracts improvement data from the study.
     - `_get_y_range(info: _ImprovementInfo, min_n_trials: int) -> Tuple[float, float]` — computes the y-axis range for the plot.

---

## Target 4: BI-population CMA-ES Restart Strategy

### Background

The CMA-ES sampler already supports an IPOP (Increasing Population) restart strategy that restarts with a larger population when the optimizer converges. However, IPOP always increases the population size, which may not be optimal for all problem landscapes. The BI-population strategy alternates between "large population" restarts (like IPOP) and "small population" restarts with a smaller-than-default population size, providing better exploration of the search space and helping escape different types of local optima.

After this change, users can specify the restart strategy:
```python
sampler = CmaEsSampler(restart_strategy="bipop")
study = create_study(sampler=sampler)
study.optimize(objective, n_trials=200)
```

### Requirements

1. **`CmaEsSampler` enhancement**: The `restart_strategy` parameter (already accepting `"ipop"` or `None`) must now also accept `"bipop"`.
   - When `restart_strategy="bipop"`, the sampler alternates between two restart modes:
     - **Large population**: doubles the population size (like IPOP).
     - **Small population**: uses a smaller population size with a random initial point.
   - The sampler tracks restart state using system attributes with keys that include the restart strategy name and restart number (e.g., `"bipop:restart_0:generation"`).
   - Internal state attributes added: `n_restarts_with_large`, `poptype`, `small_n_eval`, `large_n_eval` — these must be defined as **fields** in the `_CmaEsAttrKeys` NamedTuple (alongside existing fields like `optimizer`, `generation`, etc.), so that `sampler._attr_keys.n_restarts_with_large` etc. are accessible as attribute key strings. The `generation` field in `_CmaEsAttrKeys` must be a callable that accepts `n_restarts` (int) and returns a key string in the format `"{prefix}{restart_strategy}:restart_{n_restarts}:generation"` (e.g., `"cma:bipop:restart_0:generation"`).
   - An invalid `restart_strategy` value (not `None`, `"ipop"`, or `"bipop"`) should raise `ValueError`.
   - The existing `_restore_optimizer` method signature must be updated from `_restore_optimizer(completed_trials) -> Tuple[Optional[CmaClass], int]` to `_restore_optimizer(completed_trials, n_restarts) -> Optional[CmaClass]`. The new `n_restarts` parameter specifies which restart batch to restore from. When restoring after a restart, the returned optimizer's `generation` will be `0` (freshly initialized for that restart batch). Returns `None` if no optimizer is found for the given `n_restarts` value.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- `optuna.terminator` module fully functional with Terminator, callbacks, and evaluators
- `NSGAIIISampler` usable for multi-objective optimization with correct population management
- All three new visualization functions produce valid figures
- `CmaEsSampler(restart_strategy="bipop")` works correctly with population alternation
- Existing APIs remain unchanged (backward compatibility)
