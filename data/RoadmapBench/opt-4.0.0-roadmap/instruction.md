# Hyperparameter Optimization Framework Development Roadmap

## Overview

This library is a hyperparameter optimization framework widely used in machine learning and scientific computing. It provides automated search over parameter spaces using efficient sampling algorithms, distributed optimization via various storage backends, and rich visualization of optimization results. The framework is evolving toward stabilizing experimental APIs, expanding its file management capabilities, and introducing more sophisticated termination algorithms.

---

## Goals

Our primary goal for this release is to **officially stabilize and enhance** two experimental subsystems that have proven their value: the artifact management system (for files generated during optimization) and the journal-based distributed storage backend. By promoting these from experimental status and reorganizing their APIs, we ensure backward compatibility guarantees going forward.

In parallel, we plan to introduce **constrained optimization awareness** into the study's core trial selection properties, so that `best_trial` and `best_trials` correctly respect constraint feasibility. We will also add two new termination algorithm components — `EMMREvaluator` (Expected Minimum Model Regret) and `MedianErrorEvaluator` — which together provide a more theoretically grounded stopping criterion. Finally, a small but useful `is_exhausted()` method will be added to the grid search sampler, letting users programmatically check whether all grid combinations have been evaluated.

These changes are largely independent and can be implemented in any order.

The following capabilities are planned for this release:

- **Target 1: Artifact Store Official APIs** — Stabilize artifact management and add download/listing capabilities
- **Target 2: JournalStorage API Reorganization** — Restructure the journal storage module with renamed classes and new public import paths
- **Target 3: Constrained Optimization in Study Properties** — Make `best_trial` and `best_trials` respect constraint feasibility
- **Target 4: New Terminator Algorithms** — Add EMMR-based improvement evaluator and median-based error evaluator
- **Target 5: GridSampler Exhaustion Check** — Add a method to query whether all grid combinations have been evaluated

---

## Target 1: Artifact Store Official APIs

During hyperparameter optimization, objective functions often produce files — trained model snapshots, generated images, evaluation logs — that need to be tracked alongside trial metadata. The existing artifact upload functionality is being promoted from experimental status to a stable API, and two new functions are needed: one to download artifacts back from the store, and one to list all artifact metadata associated with a trial or study.

After this target, a user should be able to upload a file during a trial, then later retrieve the list of all artifacts linked to that trial and download them by ID.

### Requirements

1. **`ArtifactMeta` dataclass** — importable from `optuna.artifacts`. A frozen dataclass with four fields:
   - `artifact_id: str` — unique identifier
   - `filename: str` — the original filename used during upload
   - `mimetype: str` — MIME type of the artifact
   - `encoding: str | None` — content encoding (e.g. `"gzip"`), or `None`

2. **`download_artifact` function** — importable from `optuna.artifacts`. All parameters are keyword-only:
   - `artifact_store` (`ArtifactStore`) — the store to download from
   - `file_path` (`str`) — local path where the artifact will be saved
   - `artifact_id` (`str`) — identifier of the artifact to download
   - Returns `None`
   - Raises `FileExistsError` if `file_path` already exists
3. **`get_all_artifact_meta` function** — importable from `optuna.artifacts`. Signature:
   - `study_or_trial` (positional): a `Trial`, `FrozenTrial`, or `Study` object
   - `storage` (keyword-only, default `None`): a `BaseStorage` instance. Required only when `study_or_trial` is a `FrozenTrial`; for `Trial` and `Study`, storage is automatically extracted from the object
   - Returns `list[ArtifactMeta]`
   - Raises `ValueError` if `storage` is `None` and the input is a `FrozenTrial`
   - Retrieves all artifact metadata associated with the given study or trial from storage
   - When given a `Study`, returns only study-level artifacts (does not aggregate across trials)

4. **`upload_artifact` function** — the existing upload function (importable from `optuna.artifacts`) must be updated to use keyword-only parameters in the following order: `artifact_store`, `file_path`, `study_or_trial`, with `storage`, `mimetype`, and `encoding` as additional keyword-only parameters. Backward compatibility with the old positional argument order `(study_or_trial, file_path, artifact_store)` must be maintained. Return type is `str` (the artifact ID). When `mimetype` is not provided, it should be inferred from the file extension using `mimetypes.guess_type()`. If the MIME type cannot be determined, use `"application/octet-stream"` as the default. Similarly, `encoding` should be inferred from the file extension when not explicitly provided.

5. **Module exports** — `optuna.artifacts.__all__` must include: `ArtifactMeta`, `FileSystemArtifactStore`, `Boto3ArtifactStore`, `GCSArtifactStore`, `Backoff`, `get_all_artifact_meta`, `upload_artifact`, `download_artifact`.

---

## Target 2: JournalStorage API Reorganization

The journal-based storage backend enables distributed optimization over NFS by recording operation logs instead of state snapshots. The module is being reorganized from a private location to a public subpackage with clearer naming conventions. All backend classes are renamed to emphasize that they are "backends" rather than standalone "storages".

After this target, users should import journal components from `optuna.storages.journal` using the new class names, while old names remain available (with deprecation warnings) from `optuna.storages`.

### Requirements

1. **Module restructure** — Create a new public subpackage `optuna/storages/journal/` containing:
   - `__init__.py` — exports all public names listed below
   - `_base.py` — base backend class
   - `_file.py` — file-based backend and lock classes
   - `_redis.py` — Redis-based backend
   - `_storage.py` — the `JournalStorage` class itself

2. **Class renames** — The following classes must exist at their new names and be importable from `optuna.storages.journal`:
   - `BaseJournalBackend` (was `BaseJournalLogStorage`) — abstract base class with `read_logs(log_number_from: int) -> list[dict]` and `append_logs(logs: list[dict]) -> None` abstract methods
   - `BaseJournalSnapshot` (was `BaseJournalLogSnapshot`; place in `_base.py`) — abstract base class with `save_snapshot(snapshot: bytes) -> None` and `load_snapshot() -> bytes | None` abstract methods
   - `JournalFileBackend` (was `JournalFileStorage`) — file-system-based backend
   - `JournalRedisBackend` (was `JournalRedisStorage`) — Redis-based backend
   - `JournalFileSymlinkLock` — NFS-compatible lock using `os.symlink()`
   - `JournalFileOpenLock` — NFS-compatible lock using `os.open()` with `O_EXCL`
   - `JournalStorage` — the main storage class (name unchanged)

3. **Deprecation of old names** — The old class names (`BaseJournalLogStorage`, `JournalFileStorage`, `JournalRedisStorage`) must remain importable from `optuna.storages` but should be marked as deprecated. `BaseJournalLogStorage` should be a subclass of `BaseJournalBackend` decorated with `@deprecated_class`.

4. **`optuna.storages.journal.__all__`** must include: `JournalFileBackend`, `BaseJournalBackend`, `JournalFileOpenLock`, `JournalFileSymlinkLock`, `JournalRedisBackend`, `JournalStorage`.

---

## Target 3: Constrained Optimization in Study Properties

When running constrained optimization, users set constraint values on each trial via system attributes. However, the `best_trial` and `best_trials` properties currently ignore these constraints — they may return infeasible trials (constraint values > 0). This target makes these properties constraint-aware.

After this target, `study.best_trial` returns the best *feasible* trial (all constraint values ≤ 0.0), and `study.best_trials` computes the Pareto front from only feasible trials. If no feasible trials exist, `best_trial` raises `ValueError`.

### Requirements

1. **Helper module** `optuna/study/_constrained_optimization.py`:
   - Define constant `_CONSTRAINTS_KEY = "constraints"`
   - Implement `_get_feasible_trials(trials: Sequence[FrozenTrial]) -> list[FrozenTrial]`: returns only trials where `trial.system_attrs.get("constraints")` is not `None` **and** all constraint values are `<= 0.0`. Trials without a `"constraints"` key are considered **infeasible** (not included).

2. **`best_trial` property changes** in `Study`:
   - After retrieving the storage's best trial, check its constraint values
   - If the best trial has constraints and any value `> 0.0` (infeasible):
     - Get all completed trials and filter to feasible ones using `_get_feasible_trials`
     - If no feasible trials exist, raise `ValueError("No feasible trials are completed yet.")`
     - Otherwise select the feasible trial with the best objective value (respecting `study.direction`: `min` for MINIMIZE, `max` for MAXIMIZE)
   - If the best trial has no constraints or is feasible, return it as before (deep copy)

3. **`best_trials` property changes** in `Study`:
   - When any trial in the study has the `_CONSTRAINTS_KEY` in its system attributes, the Pareto front should be computed from only feasible trials (filtered via `_get_feasible_trials`)

---

## Target 4: New Terminator Algorithms

The existing termination framework allows optimization to stop when further trials are unlikely to yield improvements. Currently it offers `RegretBoundEvaluator` and `CrossValidationErrorEvaluator`. This target introduces two new components: `EMMREvaluator` (an improvement evaluator based on Expected Minimum Model Regret) and `MedianErrorEvaluator` (an error evaluator that derives its threshold from the paired improvement evaluator's outputs).

After this target, a user can create an `EMMREvaluator`, pair it with a `MedianErrorEvaluator`, and pass both to a `Terminator` for GP-based automatic stopping.

### Requirements

1. **`EMMREvaluator`** — importable from `optuna.terminator`, defined in `optuna/terminator/improvement/emmr.py`. Inherits from `BaseImprovementEvaluator`.
   - Constructor: `__init__(self, deterministic_objective: bool = False, delta: float = 0.1, min_n_trials: int = 2, seed: int | None = None)`
   - Raises `ValueError` if `min_n_trials <= 1`
   - Method: `evaluate(self, trials: list[FrozenTrial], study_direction: StudyDirection) -> float`
     - Returns `float` — the EMMR value (lower means closer to convergence)
     - If fewer than `min_n_trials` completed trials exist, or the intersection search space is empty, returns a very large float (on the order of `sys.float_info.max`, signaling "do not terminate"). When the search space is empty, a `UserWarning` should be issued.
   - Uses Gaussian Process internally (via `optuna._gp`) to fit kernel parameters and compute posterior statistics

2. **`MedianErrorEvaluator`** — importable from `optuna.terminator`, defined in `optuna/terminator/median_erroreval.py`. Inherits from `BaseErrorEvaluator`.
   - Constructor: `__init__(self, paired_improvement_evaluator: BaseImprovementEvaluator, warm_up_trials: int = 10, n_initial_trials: int = 20, threshold_ratio: float = 0.01)`
   - Raises `ValueError` if `warm_up_trials < 0`, `n_initial_trials <= 0`, or `threshold_ratio <= 0.0`
   - Method: `evaluate(self, trials: list[FrozenTrial], study_direction: StudyDirection) -> float`
     - Returns `float` — the error threshold
     - Before sufficient trials are accumulated (`< warm_up_trials + n_initial_trials` complete trials), returns a negative value (approximately `-sys.float_info.min`, signaling "do not terminate")
     - On first call with sufficient data: evaluates the paired improvement evaluator on progressively larger windows of initial trials, takes the median of all these improvement values, multiplies by `threshold_ratio`, and caches the result
     - All subsequent calls return the cached threshold

3. **Module exports** — `optuna.terminator.__all__` must include both `EMMREvaluator` and `MedianErrorEvaluator`.

---

## Target 5: GridSampler Exhaustion Check

When using `GridSampler`, the user may want to programmatically check whether all parameter combinations have been evaluated, especially in interactive or distributed settings. Currently there is no public API for this — the sampler only stops optimization internally.

After this target, a user can call `sampler.is_exhausted(study)` to check if the grid is fully covered.

### Requirements

1. **`is_exhausted` method** on `GridSampler` class (in `optuna/samplers/_grid.py`):
   - Signature: `is_exhausted(self, study: Study) -> bool`
   - Returns `True` if all grid combinations have been evaluated (no unvisited grid IDs remain), `False` otherwise

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- Deprecated old names still importable with deprecation warnings
- Constraint-aware `best_trial` raises `ValueError` when no feasible trials exist
- `EMMREvaluator` returns finite values with sufficient trials and large values with insufficient data
- `MedianErrorEvaluator` caches its threshold after first computation
- `GridSampler.is_exhausted()` correctly reports grid coverage
