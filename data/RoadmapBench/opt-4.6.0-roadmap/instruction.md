# Black-Box Optimization Framework Development Roadmap

## Overview

This library is a black-box optimization framework widely used for hyperparameter tuning and automated machine learning. Its development is progressively enhancing the performance and usability of its Gaussian Process-based sampler, storage backends, and core enumeration types.

---

## Goals

Our primary goal for this release is to substantially accelerate the Gaussian Process-based sampler (GPSampler) by introducing parallelized acquisition function optimization and modernizing the GP regression internals. The batched L-BFGS-B optimizer enables evaluating multiple starting points concurrently (leveraging greenlet when available), while the GP regressor is upgraded to cache pairwise squared differences, use a numerically stable matrix factorization for improved speed, and support joint posterior computation.

In parallel, several independent improvements are ready to land: a breaking change to the trial state enumeration's string representation to use standard `enum.Enum` conventions, converting journal storage's log reading from eager list materialization to lazy generator-based iteration, and fixing a concurrency bug in the cached storage layer along with adding validation to cross-study trial copying.

The following capabilities are planned for this release:

- **Target 1: Batched L-BFGS-B Optimization Module** — Parallelizes acquisition function optimization by batching multiple L-BFGS-B runs
- **Target 2: GP Regressor Enhancements** — Caches squared differences, uses a stable matrix factorization, supports joint posterior, and internalizes kernel parameter fitting
- **Target 3: Trial State String Representation** — Aligns `TrialState.__str__` with standard `enum.Enum` behavior
- **Target 4: Journal Storage Lazy Evaluation** — Converts `read_logs` from list materialization to generator-based iteration
- **Target 5: Storage and Study Improvements** — Fixes cached storage concurrency bug and adds cross-study copy validation

---

## Target 1: Batched L-BFGS-B Optimization Module

The GP sampler's suggestion latency is dominated by the sequential optimization of the acquisition function from many random starting points. When the objective function evaluates in seconds to minutes, this overhead is significant. We plan to introduce a batched L-BFGS-B optimizer that runs multiple starting points concurrently when the `greenlet` package is available, while falling back to sequential execution when greenlet is unavailable or the batch size is 1.

This module should provide identical numerical results to calling `scipy.optimize.fmin_l_bfgs_b` individually on each starting point — the batching is purely for throughput, not for changing the optimization algorithm. A typical usage is: prepare a batch of initial points as a 2D array, call the batched optimizer with a function that accepts and returns batched arrays, and receive the optimized points, function values, and iteration counts.

### Requirements

1. **`batched_lbfgsb` function**, importable from `optuna._gp.batched_lbfgsb`:
   - Signature: `batched_lbfgsb(func_and_grad, x0_batched, batched_args=(), bounds=None, m=10, factr=1e7, pgtol=1e-5, max_evals=15000, max_iters=15000, max_line_search=20)`
   - `func_and_grad`: a callable that takes a 2D array `x` of shape `(batch_size, dim)` as the first argument, followed by any additional batched arguments, and returns a tuple `(fvals, grads)` where `fvals` has shape `(batch_size,)` and `grads` has shape `(batch_size, dim)`
   - `x0_batched`: a 2D numpy array of shape `(batch_size, dim)` — the initial points for optimization
   - `batched_args`: a tuple of lists, each of length `batch_size`, providing per-element extra arguments to `func_and_grad`. When the batched function is called, all lists are passed directly (not unpacked per element). For example, `batched_args=([alpha1, alpha2], [beta1, beta2])` results in `func_and_grad(x_batched, [alpha1, alpha2], [beta1, beta2])`
   - `bounds`: either `None` or a list of `(lower, upper)` tuples with length equal to `dim`
   - Returns a tuple `(xs_opt, fvals_opt, n_iterations)` — all numpy arrays of shapes `(batch_size, dim)`, `(batch_size,)`, and `(batch_size,)` respectively
   - Input validation: `x0_batched` must be 2D (raise `ValueError` if not); each element of `batched_args` must have length equal to `batch_size` (raise `AssertionError` if not); `bounds` shape must be `(dim, 2)` if not `None` (raise `AssertionError` if not)

2. **Greenlet-based parallelism**:
   - When the `greenlet` package is available and `batch_size > 1`, run multiple L-BFGS-B instances concurrently for improved throughput
   - When `greenlet` is unavailable or `batch_size == 1`, fall back to sequential execution, calling `scipy.optimize.fmin_l_bfgs_b` individually for each starting point
   - The module should expose `_greenlet_imports` (an object with an `is_successful()` method) indicating whether greenlet is available at import time

3. **Numerical equivalence**: for the same inputs, the batched function must produce results identical to calling `scipy.optimize.fmin_l_bfgs_b` individually on each element — same `xs_opt`, `fvals_opt`, and `n_iterations` values

---

## Target 2: GP Regressor Enhancements

The GP regressor class (`GPRegressor` in `optuna._gp.gp`) currently recomputes pairwise squared differences on every kernel evaluation and uses explicit matrix inversion for the covariance, which is both slow and numerically unstable. We plan to modernize it by caching squared differences at construction time, adopting a numerically stable matrix factorization, supporting joint posterior computation (returning the full covariance matrix), and internalizing the kernel parameter fitting as an instance method.

### Requirements

1. **Cached squared differences**: `GPRegressor.__init__` should precompute and store pairwise squared differences between all training points as `_squared_X_diff` (shape `(n_train, n_train, n_params)`), with appropriate handling for categorical parameters. The `kernel()` method should support being called with no positional arguments, returning the training-training kernel matrix. The existing signature and behavior when called with positional arguments (`X1`, optionally `X2`) should be preserved.

2. **Numerically stable matrix operations**: `_cache_matrix()` should adopt a numerically stable matrix decomposition for the covariance matrix, storing the result as `_cov_Y_Y_chol`. The previous explicit inverse (`_cov_Y_Y_inv`) should no longer be used.

3. **Joint posterior**: `posterior(x, joint=False)` gains an optional `joint` keyword argument.
   - When `joint=False` (default): returns `(mean, var)` where `var` is the marginal variance per point, same shape as `mean`. Handles both single-point input (`x.ndim == 1`) and batched input, squeezing output dimensions accordingly.
   - When `joint=True`: returns `(mean, covar)` where `covar` is the full covariance matrix with shape `(*x_shape[:-1], x_shape[-2])`. Requires batched input (asserts `not is_single_point`). The diagonal of `covar` is clamped to be non-negative. The `covar` matrix should be symmetric and positive semi-definite.

4. **`_fit_kernel_params` as instance method**: the standalone function `_fit_kernel_params(X, Y, is_categorical, ...)` should be replaced by an instance method `GPRegressor._fit_kernel_params(self, log_prior, minimum_noise, deterministic_objective, gtol)` that fits kernel parameters in place (updating `inverse_squared_lengthscales`, `kernel_scale`, `noise_var`) and returns `self`. The public `fit_kernel_params(X, Y, is_categorical, ...)` function should create a `GPRegressor` instance and call `._fit_kernel_params(...)` on it.

---

## Target 3: Trial State String Representation

The `TrialState` enumeration (an `IntEnum`) currently defines a custom `__repr__` that delegates to `str()`, which on Python 3.11+ returns the bare integer value (e.g., `"1"` instead of `"TrialState.COMPLETE"`). We plan to align the string representation with standard `enum.Enum` conventions so that `str(TrialState.COMPLETE)` always returns the human-readable name form regardless of Python version.

### Requirements

1. **Remove the custom `__repr__` method** from `TrialState`.
2. **Set `__str__ = enum.Enum.__str__`** as a class attribute, so that `str(TrialState.COMPLETE)` returns `"TrialState.COMPLETE"` (not `"1"`).
3. After this change:
   - `str(TrialState.COMPLETE)` → `"TrialState.COMPLETE"`
   - `str(TrialState.RUNNING)` → `"TrialState.RUNNING"`
   - `repr(TrialState.COMPLETE)` → `"<TrialState.COMPLETE: 1>"` (the default `IntEnum.__repr__`)

---

## Target 4: Journal Storage Lazy Evaluation

The journal storage backends (`JournalFileBackend`, `JournalRedisBackend`) currently read all log entries into a list before returning. For large studies with many trials, this eager materialization consumes unnecessary memory. We plan to convert `read_logs` to return a lazy iterator (generator) instead, so log entries are yielded one at a time and processed incrementally.

### Requirements

1. **`BaseJournalBackend.read_logs`** abstract method signature: change the return type annotation from `list[dict[str, Any]]` to `Iterable[dict[str, Any]]` (import from `collections.abc`).

2. **`JournalFileBackend.read_logs`**: convert from building a list and returning it, to a generator function that `yield`s each parsed log entry as it is read from the file. The return type should be `Generator[dict[str, Any], None, None]`.

3. **`JournalRedisBackend.read_logs`**: similarly convert to a generator. When there are no logs (max log number is `None`), the generator should simply `return` (empty generator) instead of returning an empty list.

4. **`JournalStorageReplayResult.apply_logs`**: the `logs` parameter type should accept `Iterable[dict[str, Any]]` instead of `list[dict[str, Any]]`.

5. **Backward compatibility**: existing code that wraps `read_logs()` in `list()` should continue to work. The generator must yield entries in the same order as the previous list implementation.

---

## Target 5: Storage and Study Improvements

The cached storage layer has a concurrency bug: when two independent storage instances share the same database and create trials concurrently (one running, one completed), some trials can appear missing from query results. Additionally, the `copy_study` function does not validate that source trials have the correct number of objective values for the destination study, leading to silent data corruption.

### Requirements

1. **Fix `_CachedStorage` concurrency bug**: When two independent `_CachedStorage` instances share the same underlying database and create trials concurrently (e.g., one creates a running trial, the other creates a completed trial), all trials must be visible to both storages when queried. The current implementation can lose track of trials in this scenario.

2. **Fix `_CachedStorage._get_cached_trial`**: `_get_cached_trial` should determine whether to return a cached trial based on the trial's actual finished state, ensuring correct behavior even under concurrent modifications.

3. **`_CachedStorage.get_best_trial`**: should return the correct best trial for the study based on the optimization direction.

4. **`RDBStorage._get_best_trial_id`**: add a new method `_get_best_trial_id(self, study_id, direction) -> int` that returns the trial ID of the best trial for the given study and optimization direction.

5. **`copy_study` validation**: `copy_study` should validate that each source trial's value count matches the destination study's direction count before copying, raising `ValueError` on mismatch.

---

## Completion Criteria

- All new modules and functions importable from their documented paths
- Existing public APIs remain unchanged (backward compatibility) except for the documented TrialState string representation change
- GP regressor posterior results are numerically consistent between marginal and joint modes
- Batched L-BFGS-B produces results identical to sequential scipy.optimize.fmin_l_bfgs_b
- Journal storage backends yield log entries lazily without breaking existing consumers
- Cached storage correctly tracks trial states across concurrent storage instances
