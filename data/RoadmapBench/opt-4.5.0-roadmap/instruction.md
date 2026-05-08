# Bayesian Optimization Framework — GP and Sampler Architecture Roadmap

## Overview

This library is a framework for black-box optimization, widely used for hyperparameter tuning in machine learning and experimental design in scientific domains. Its Gaussian Process (GP) module provides a native Bayesian optimization backend with competitive speed and minimal dependencies.

---

## Goals

Our primary goal for this release is to extend the GP-based sampler to support **constrained multi-objective optimization**. This requires refactoring the internal acquisition function module from a procedural design to an object-oriented class hierarchy, culminating in a new `ConstrainedLogEHVI` acquisition function class. Once the class hierarchy is in place, the GP sampler can be updated to accept constraint functions alongside multiple objectives — a capability that was previously restricted to single-objective or unconstrained multi-objective settings.

In parallel, we plan to land an independent improvement: enabling the CMA-ES sampler to handle one-dimensional search spaces (it currently falls back to independent random sampling).

The following capabilities are planned for this release:

- **Target 1: GP Acquisition Function Class Hierarchy** — Refactor the acquisition function module into a class-based design and introduce constrained multi-objective support
- **Target 2: GP Sampler Constrained Multi-Objective Integration** — Wire the new acquisition function classes into the GP sampler so users can run constrained multi-objective studies
- **Target 3: CMA-ES One-Dimensional Search Space Support** — Allow the CMA-ES sampler to optimize single-parameter search spaces natively

---

## Target 1: GP Acquisition Function Class Hierarchy

The GP module's acquisition function code currently uses a procedural design with enum-based dispatch (`AcquisitionFunctionType` enum, a `create_acqf_params` factory, and standalone `eval_acqf` / `eval_acqf_no_grad` / `eval_acqf_with_grad` functions). As we add more acquisition function variants — especially constrained and multi-objective ones — this approach becomes unwieldy. We plan to refactor to a class hierarchy with a common abstract base class, where each acquisition function encapsulates its own state and evaluation logic.

This refactoring also requires updating two supporting internal modules: the GP regression model (currently a plain dataclass `KernelParamsTensor`) needs to become a proper class that encapsulates kernel parameters along with training data and posterior computation; and the search space representation needs to accept distribution dictionaries directly instead of requiring pre-computed raw arrays.

After the refactoring, we introduce the key new capability: a `ConstrainedLogEHVI` class that combines Expected Hypervolume Improvement with constraint satisfaction probabilities, enabling constrained multi-objective Bayesian optimization.

A typical usage after implementation: create a `GPRegressor` with training data and kernel parameters, wrap it in a `LogEI` or `ConstrainedLogEHVI` acquisition function, and call `acqf.eval_acqf(x)` to evaluate the acquisition function at candidate points — all through a uniform interface.

### Requirements

1. **GP Regressor class** (`optuna._gp.gp.GPRegressor`): Replace the existing `KernelParamsTensor` frozen dataclass with a `GPRegressor` class that encapsulates both kernel hyperparameters and training data.
   - Constructor accepts: `is_categorical` (bool tensor), `X_train` (float64 tensor, shape `(n_samples, n_params)`), `y_train` (float64 tensor, shape `(n_samples,)`), `inverse_squared_lengthscales` (float64 tensor, shape `(n_params,)`), `kernel_scale` (float64 scalar tensor), `noise_var` (float64 scalar tensor).
   - `length_scales` property: returns `1.0 / sqrt(inverse_squared_lengthscales)` as a numpy array.
   - `_cache_matrix()` method: precomputes internal state needed for efficient posterior computation. Must be called before `posterior()`.
   - `kernel(X1, X2)` method: computes the Matern 5/2 kernel matrix. Uses squared Euclidean distance for continuous parameters and Hamming distance (0/1) for categorical parameters, weighted by `inverse_squared_lengthscales`, scaled by `kernel_scale`.
   - `posterior(x)` method: returns `(mean, var)` tuple using the cached inverse matrices. Variance is clamped to `min=0.0`.
   - The existing `fit_kernel_params` function should return a `GPRegressor` (with `_cache_matrix()` already called) instead of the old `KernelParamsTensor`.

2. **Search space class** (`optuna._gp.search_space.SearchSpace`): Refactor to accept a distribution dictionary.
   - Constructor accepts: `optuna_search_space: dict[str, BaseDistribution]` — a mapping from parameter names to distribution objects (`FloatDistribution`, `IntDistribution`, `CategoricalDistribution`).
   - Exposes: `dim` (int), `is_categorical` (bool array), `discrete_indices` (int array), `continuous_indices` (int array).
   - Methods: `get_normalized_params(trials)`, `get_unnormalized_param(normalized_param)`, `sample_normalized_params(n, rng)`, `get_choices_of_discrete_params()`.

3. **Base acquisition function class** (`optuna._gp.acqf.BaseAcquisitionFunc`): An abstract base class.
   - Constructor accepts: `length_scales: np.ndarray`, `search_space: SearchSpace`.
   - Abstract method: `eval_acqf(x: torch.Tensor) -> torch.Tensor` — evaluates the acquisition function at candidate point(s). `x` shape is `(..., n_params)`, return shape is `(...)`.
   - Concrete method: `eval_acqf_no_grad(x: np.ndarray) -> np.ndarray` — wraps `eval_acqf` with `torch.no_grad()`, converting numpy ↔ tensor.
   - Concrete method: `eval_acqf_with_grad(x: np.ndarray) -> tuple[float, np.ndarray]` — evaluates and returns `(value, gradient)` via autograd. Input `x` must be 1D.

4. **Single-objective acquisition function classes**: Each takes a `GPRegressor`, `SearchSpace`, and type-specific parameters. Each calls `super().__init__(gpr.length_scales, search_space)`.
   - `LogEI(gpr, search_space, threshold, stabilizing_noise=1e-12)`: Log Expected Improvement. When `threshold` is `-inf`, returns zeros (no feasible baseline).
   - `LogPI(gpr, search_space, threshold, stabilizing_noise=1e-12)`: Log Probability of Improvement. Computes `log P(y >= threshold)` using the posterior.
   - `UCB(gpr, search_space, beta)`: Upper Confidence Bound. Returns `mean + sqrt(beta * var)`.
   - `LCB(gpr, search_space, beta)`: Lower Confidence Bound. Returns `mean - sqrt(beta * var)`.

5. **Constrained single-objective** (`ConstrainedLogEI`):
   - Constructor: `ConstrainedLogEI(gpr, search_space, threshold, constraints_gpr_list, constraints_threshold_list, stabilizing_noise=1e-12)`.
   - `constraints_gpr_list` is a list of `GPRegressor` instances (one per constraint dimension); `constraints_threshold_list` is a list of float thresholds.
   - `eval_acqf(x)` returns the log-space product of objective improvement probability and all constraint satisfaction probabilities.

6. **Multi-objective acquisition function** (`LogEHVI`):
   - Constructor: `LogEHVI(gpr_list, search_space, Y_train, n_qmc_samples, qmc_seed, stabilizing_noise=1e-12)`.
   - `gpr_list` is a list of `GPRegressor` instances (one per objective); `Y_train` is a torch tensor of shape `(n_samples, n_objectives)`.
   - `eval_acqf(x)` computes the log Expected Hypervolume Improvement.

7. **Constrained multi-objective acquisition function** (`ConstrainedLogEHVI`):
   - Constructor: `ConstrainedLogEHVI(gpr_list, search_space, Y_feasible, n_qmc_samples, qmc_seed, constraints_gpr_list, constraints_threshold_list, stabilizing_noise=1e-12)`.
   - `Y_feasible` is a torch tensor of feasible objective values, or `None` if all trials are infeasible.
   - When `Y_feasible is not None`, `eval_acqf(x)` combines hypervolume improvement with constraint satisfaction probabilities (in log space). When `Y_feasible is None`, `eval_acqf(x)` optimizes only constraint satisfaction.

8. **Remove old API**: Remove the old procedural acquisition function API from `optuna._gp.acqf` — the enum-based dispatch mechanism, parameter dataclasses, and standalone evaluation functions are fully replaced by the class hierarchy above.

---

## Target 2: GP Sampler Constrained Multi-Objective Integration

The GP sampler (`GPSampler`) currently raises a `ValueError` when a user provides both `constraints_func` and multiple optimization directions. With the new `ConstrainedLogEHVI` class from Target 1, we can remove this restriction and allow constrained multi-objective studies.

After implementation, a user can create a constrained multi-objective study like this:

```python
sampler = GPSampler(constraints_func=my_constraints)
study = create_study(directions=["minimize", "minimize"], sampler=sampler)
study.optimize(objective, n_trials=100)
```

### Requirements

1. **Remove the constrained multi-objective restriction**: The `GPSampler` currently raises `ValueError("GPSampler does not support constrained multi-objective optimization")` when both `constraints_func` is set and the study has multiple directions. Remove this check so that constrained multi-objective optimization proceeds normally.

2. **Integrate `ConstrainedLogEHVI`**: When the study has multiple objectives and `constraints_func` is provided, construct a `ConstrainedLogEHVI` acquisition function (using one `GPRegressor` per objective and one per constraint dimension) instead of the plain `LogEHVI`.

3. **Constraint sign convention**: Ensure that the internal constraint modeling correctly reflects the user-facing constraint convention (`constraints_func` returns values ≤ 0 for feasible trials). The constraint GP regressors and `LogPI` threshold must be configured so that constraint satisfaction probability is high for feasible trials.

4. **Update internal references**: Update the GP sampler's internal code to use the new class-based API from Target 1 (e.g., constructing acquisition function objects instead of using the old procedural API).

5. **Preserve existing constraint after-trial behavior**: The existing `_process_constraints_after_trial` logic and its invocation from `after_trial` must remain unchanged. In particular, when `constraints_func` returns `NaN`, a `ValueError` is raised and `None` is stored as the constraint value in `system_attrs`.

---

## Target 3: CMA-ES One-Dimensional Search Space Support

The CMA-ES sampler (`CmaEsSampler`) currently checks if the search space has only one dimension and, if so, returns an empty dict from `sample_relative()` — effectively falling back to independent random sampling. This is unnecessarily restrictive: the underlying `cmaes` library supports one-dimensional optimization. We plan to remove this restriction.

After implementation, a user can use `CmaEsSampler` on a single-parameter objective without it silently falling back to random search.

### Requirements

1. **Remove the 1D fallback**: Remove the restriction in `CmaEsSampler` that causes it to fall back to independent sampling for single-dimensional search spaces. The CMA-ES algorithm should handle 1D search spaces natively.

2. **Handle separable CMA with 1D**: When `use_separable_cma=True` and the search space is 1D, emit a `UserWarning` with the message: `"Separable CMA-ES does not operate meaningfully on single-dimensional search spaces. The setting `use_separable_cma=True` will be ignored."` — and fall through to use the standard CMA algorithm instead of `SepCMA`.

---

## Completion Criteria

- All new classes (`GPRegressor`, `BaseAcquisitionFunc`, `LogEI`, `LogPI`, `UCB`, `LCB`, `ConstrainedLogEI`, `LogEHVI`, `ConstrainedLogEHVI`) are importable from their documented paths
- `GPSampler` accepts `constraints_func` with multi-objective studies without raising errors
- `CmaEsSampler` handles 1D search spaces via the CMA algorithm
- Existing APIs and behaviors remain unchanged (backward compatibility)
