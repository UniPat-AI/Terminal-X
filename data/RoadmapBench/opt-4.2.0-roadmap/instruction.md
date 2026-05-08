# Hyperparameter Optimization Framework Development Roadmap

## Overview

This library is a flexible hyperparameter optimization framework designed for machine learning and research applications. It supports a variety of sampling strategies (Tree-structured Parzen Estimators, Gaussian Process-based Bayesian Optimization, CMA-ES, NSGA-II, etc.), pluggable storage backends (in-memory, SQLite, MySQL/PostgreSQL via SQLAlchemy), a command-line interface for study management, and a pruning system for early termination of unpromising trials.

---

## Goals

Our primary goal in this release is to extend the framework's constrained optimization capabilities and its scalability for large-scale distributed workloads. The Gaussian Process sampler (`GPSampler`) currently supports unconstrained single-objective optimization; we plan to extend it with inequality constraint support, enabling users to specify constraint functions that guide the search toward feasible regions of the parameter space. In parallel, we are introducing a gRPC-based storage proxy that sits between optimization workers and the database, enabling shared caching and reduced database load when hundreds of workers run simultaneously.

Alongside these core additions, we plan to improve the command-line interface by adding a new plain-text output format, and fix two bugs: the default sampler selection when loading multi-objective studies, and the minimum data requirement for the Wilcoxon signed-rank pruner.

The following capabilities are planned for this release:

- **Target 1: GPSampler Constraint Support** — Enable the Gaussian Process sampler to handle inequality-constrained optimization
- **Target 2: gRPC Storage Proxy** — Introduce a proxy server and client for scalable distributed optimization
- **Target 3: CLI Value Output Format** — Add a plain-text `value` output format to all CLI listing commands
- **Target 4: Study & Pruner Bug Fixes** — Fix default sampler for multi-objective `load_study` and Wilcoxon pruner startup behavior

---

## Target 1: GPSampler Constraint Support

Gaussian process-based Bayesian optimization is popular in domains like materials science and engineering where evaluations are expensive and constraints must be satisfied. Currently, the `GPSampler` only supports unconstrained optimization. Users who need constrained optimization must fall back to `TPESampler`, which supports a `constraints_func` parameter. This target extends `GPSampler` with the same constraint interface, using a probability-of-feasibility approach: each constraint is modeled by a separate GP, and the acquisition function is augmented with log-probability-of-feasibility terms.

A typical usage would be: create a `GPSampler` with a `constraints_func` that returns a sequence of constraint values (feasible when all values ≤ 0), then optimize normally. The sampler will balance exploration of the objective with satisfaction of constraints.

### Requirements

1. **`GPSampler` constructor: `constraints_func` parameter** — Add a new keyword-only parameter `constraints_func` to `GPSampler.__init__()`, importable from `optuna.samplers`.
   - Type: `Callable[[FrozenTrial], Sequence[float]] | None`, default `None`
   - When not `None`, a call to `warn_experimental_argument("constraints_func")` (from `optuna._experimental`) should be issued at construction time
   - The sampler must store this function and ensure that after each trial completes, constraint values are recorded in the trial's system attributes under the key `_CONSTRAINTS_KEY` (from `optuna.samplers._base`)

2. **`logpi` acquisition function** — Add a `logpi` function in the acquisition function module (`optuna._gp.acqf`):
   - Signature: `logpi(mean: torch.Tensor, var: torch.Tensor, f0: float) -> torch.Tensor`
   - Returns the log probability that a sample from N(mean, var) is ≤ f0, i.e., `log Φ((f0 - mean) / sqrt(var))` where Φ is the standard normal CDF
   - Add a corresponding enum value `LOG_PI = 3` to `AcquisitionFunctionType`

3. **`ConstrainedAcquisitionFunctionParams`** — Add a new dataclass in `optuna._gp.acqf` that extends `AcquisitionFunctionParams`:
   - Additional field: `acqf_params_for_constraints: list[AcquisitionFunctionParams]`
   - Class method `from_acqf_params(cls, acqf_params, acqf_params_for_constraints)` that constructs an instance from an existing `AcquisitionFunctionParams` plus a list of constraint acquisition function params

4. **`create_acqf_params` update** — The existing `create_acqf_params` function must accept an optional `max_Y: float | None = None` parameter. When `max_Y` is `None`, it uses `np.max(Y)` as before; when provided, it uses the given value directly.

5. **`eval_acqf` update** — The acquisition function evaluator must:
   - Handle `LOG_PI` type by calling `logpi`
   - Handle `-np.inf` as `max_Y` for `LOG_EI`: when `max_Y` is negative infinity (all trials infeasible), return `torch.tensor(0.0, dtype=torch.float64)` instead of computing logEI
   - After computing the base acquisition value `f_val`, check if `acqf_params` is a `ConstrainedAcquisitionFunctionParams`; if so, sum up `eval_acqf` for each constraint params and add to `f_val`

6. **Constrained sampling logic in `sample_relative`** — When `constraints_func` is set, the sampler must incorporate constraint satisfaction into the acquisition function optimization:
   - Retrieve constraint values from completed trials (stored in system attributes under `_CONSTRAINTS_KEY`) and determine feasibility (all constraint values ≤ 0)
   - Use `ConstrainedAcquisitionFunctionParams` to combine the objective acquisition function with per-constraint `LOG_PI` acquisition functions
   - Handle the all-infeasible case gracefully (no feasible best point available)

7. **Infinite value handling** — When objective scores or constraint values contain `+/-inf`, the sampler should clamp them to the range of finite values and issue a warning. This handling should be applied consistently to both objective scores and constraint values.

8. **Constraint value retrieval** — The constrained sampling logic must be able to retrieve constraint values from completed trials and determine their feasibility (all constraints ≤ 0). If the number of constraints differs across trials, a `ValueError` should be raised.

---

## Target 2: gRPC Storage Proxy

In large-scale distributed optimization with hundreds of workers, the relational database becomes a bottleneck. This target introduces a gRPC-based storage proxy that sits between optimization workers and the database, proxying all storage API calls. The proxy enables shared caching of study and trial data across multiple workers connected to the same proxy instance, significantly reducing database load.

A typical deployment: start a proxy server pointing at an RDB storage, then have workers use `GrpcStorageProxy(host="localhost", port=13000)` as their storage. The proxy transparently handles all storage operations.

### Requirements

1. **Protocol definition** — Define a gRPC service `StorageService` in a proto file (`optuna/storages/_grpc/api.proto`) that mirrors the `BaseStorage` interface. The service must include RPCs for all storage operations:
   - Study operations: `CreateNewStudy`, `DeleteStudy`, `SetStudyUserAttribute`, `SetStudySystemAttribute`, `GetStudyIdFromName`, `GetStudyNameFromId`, `GetStudyDirections`, `GetStudyUserAttributes`, `GetStudySystemAttributes`, `GetAllStudies`
   - Trial operations: `CreateNewTrial`, `SetTrialParameter`, `SetTrialStateValues`, `SetTrialIntermediateValue`, `SetTrialUserAttribute`, `SetTrialSystemAttribute`, `GetTrialIdFromStudyIdTrialNumber`, `GetTrial`, `GetTrials`
   - Direction enum values: `MINIMIZE = 0`, `MAXIMIZE = 1`
   - TrialState enum values: `WAITING = 0`, `RUNNING = 1`, `COMPLETE = 2`, `PRUNED = 3`, `FAIL = 4`
   - The `GetTrials` RPC accepts `study_id`, optional `included_trial_ids` (set of trial IDs to always include even if cached), and `trial_id_greater_than` (for incremental fetching)
   - Generated Python code goes in `optuna/storages/_grpc/auto_generated/`

2. **`run_grpc_proxy_server` function** — Importable from `optuna.storages`:
   - Signature: `run_grpc_proxy_server(storage: BaseStorage, *, host: str = "localhost", port: int = 13000, thread_pool: ThreadPoolExecutor | None = None) -> None`
   - Mark as experimental using the `@experimental_func` decorator
   - Creates a gRPC server with the given storage backend and blocks until termination
   - Default thread pool: `ThreadPoolExecutor(max_workers=10)`

3. **`GrpcStorageProxy` class** — Importable from `optuna.storages`, extends `BaseStorage`:
   - Mark as experimental using the `@experimental_class` decorator
   - Constructor: `__init__(self, *, host: str = "localhost", port: int = 13000)`
   - Implements all `BaseStorage` abstract methods by forwarding to the gRPC server
   - Maps gRPC errors to Python exceptions: `NOT_FOUND` → `KeyError`, `ALREADY_EXISTS` → `DuplicatedStudyError`, `FAILED_PRECONDITION` → `RuntimeError`, `INVALID_ARGUMENT` → `ValueError`
   - Supports pickling (`__getstate__`/`__setstate__`) by excluding the gRPC stub and cache from serialized state, reconstructing them on deserialization

4. **Client-side caching** — `GrpcStorageProxy` must implement client-side trial caching:
   - Maintain a per-study cache of `FrozenTrial` objects keyed by trial number
   - Track `unfinished_trial_ids` (to re-fetch on each call) and `last_finished_trial_id` (for incremental fetching)
   - `get_all_trials` reads from cache, fetching only new/updated trials from the server
   - Cache is thread-safe (protected by a lock)

5. **Server implementation** — The server-side service (`OptunaStorageProxyService`) delegates all operations to the underlying `BaseStorage`. It also includes:
   - A `make_server(storage, host, port, thread_pool=None) -> grpc.Server` factory (non-public, used by tests)
   - A `GetTrials` implementation that supports incremental fetching: returns trials matching `included_trial_ids` OR having `trial_id > trial_id_greater_than`

6. **Lazy imports** — gRPC dependencies (`grpc`, `api_pb2`, `api_pb2_grpc`) are lazily imported using `optuna._imports.try_import`, so users who don't use gRPC are not affected by missing `grpcio`/`protobuf` packages. The lazy import module is at `optuna/storages/_grpc/grpc_imports.py`.

7. **Test infrastructure** — Update `optuna.testing.storages`:
   - Add `"grpc"` to the `STORAGE_MODES` list
   - In `StorageSupplier`, when mode is `"grpc"`: create an `RDBStorage` with SQLite, start a gRPC server on a free port (range 13000-13099) in a background thread, and return a `GrpcStorageProxy` client
   - Clean up the server on `__exit__` by calling `server.stop(None)` and joining the thread

---

## Target 3: CLI Value Output Format

The command-line interface currently supports `table`, `json`, and `yaml` output formats for listing studies, trials, and best trials. However, users who want machine-readable plain-text output (e.g., for piping to other tools) lack a simple option. This target adds a `value` format that outputs space-separated values, one row per line, without headers or borders.

### Requirements

1. **`value` format choice** — Add `"value"` to the `choices` tuple for the `--format` / `-f` argument in the `_Studies` command (for `optuna studies`). It should appear first in the choices list: `("value", "json", "table", "yaml")`.

2. **`_dump_value` function behavior** — The `_dump_value(records, header)` function in `optuna/cli.py`:
   - For each record, join the values (in header order) with spaces, treating `None` values as empty strings
   - Join rows with newlines
   - The `_format_output` function should call `_dump_value` for `"value"` format uniformly (for both single-record and list inputs)

3. **Empty database handling** — The `_dump_table` function must handle the case where `records` is an empty list (no studies/trials in the database):
   - When `len(rows) == 0`, `max_width` for each column should be just the header width (`len(header[column])`) rather than attempting `max(...)` over an empty sequence

---

## Target 4: Study & Pruner Bug Fixes

### load_study Default Sampler

When a multi-objective study is loaded via `load_study()` without specifying a sampler, the function currently defaults to `TPESampler` (the single-objective default). This is incorrect — multi-objective studies should default to `NSGAIISampler`.

**Requirements:**
- In `load_study()` (in `optuna/study/study.py`), after constructing the `Study` object, check: if `sampler is None` and the study has more than one direction (`len(study.directions) > 1`), replace the study's sampler with `samplers.NSGAIISampler()`
- Single-objective studies should continue to use `TPESampler` as the default

### Wilcoxon Pruner Startup Steps

The `WilcoxonPruner` currently defaults to `n_startup_steps=0`, meaning it can attempt pruning from the very first step. However, the Wilcoxon signed-rank test requires at least 2 data points to produce a valid result. With SciPy ≥ 1.15, passing fewer than 2 data points causes an input validation error.

**Requirements:**
- Change the default value of `n_startup_steps` from `0` to `2` in `WilcoxonPruner.__init__`
- In the pruning logic, enforce a minimum of 2 data points regardless of `n_startup_steps`: change the comparison from `len(diff_values) < self._n_startup_steps` to `len(diff_values) < max(2, self._n_startup_steps)`
- Update the docstring to state that the default is 2 and that pruning cannot occur at the first and second steps even if `n_startup_steps` is set to 0 or 1

---

## Completion Criteria

- `GPSampler` accepts `constraints_func` and correctly optimizes under inequality constraints
- `GrpcStorageProxy` and `run_grpc_proxy_server` are importable from `optuna.storages` and pass standard storage tests
- CLI commands accept `--format value` and produce correct plain-text output
- `load_study` uses `NSGAIISampler` for multi-objective studies when no sampler is specified
- `WilcoxonPruner` defaults to `n_startup_steps=2` and enforces a minimum of 2 data points
- All existing APIs remain backward-compatible
