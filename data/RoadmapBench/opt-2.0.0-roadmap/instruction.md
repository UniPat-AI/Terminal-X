# Hyperparameter Optimization Framework Development Roadmap

## Overview

This library is a framework for hyperparameter optimization (HPO) in Python, designed to automate the search for optimal hyperparameters across machine learning models and other black-box functions. Its development focuses on making optimization accessible, efficient, and extensible through modular samplers, pruners, and analysis tools.

---

## Goals

Our primary goal for this release is to overhaul the hyperparameter importance analysis module. We plan to replace the external fANOVA dependency with a built-in implementation based on scikit-learn's random forests, making the evaluator self-contained and introducing configurable parameters for tree depth and count. This new evaluator will become the default for importance assessment, and we will add a new visualization function to plot importances directly. Together, these changes make the importance module a first-class, zero-extra-dependency feature of the framework.

In parallel, we are introducing a trial creation API that allows users to programmatically construct and add pre-evaluated trials to studies — useful for bootstrapping studies from historical data or migrating between storage backends. We also plan to add new visualization capabilities: an empirical distribution function (EDF) plot for comparing search spaces, and a Pareto front plot for multi-objective optimization studies. Finally, we are building two pieces of internal infrastructure — a deprecation decorator system for managing API lifecycle, and a deferred import utility for cleanly handling optional dependencies.

The following capabilities are planned for this release:

- **Target 1: Hyperparameter Importance Module Overhaul** — Replace the external fANOVA dependency with a built-in implementation and add importance visualization
- **Target 2: Trial Creation API** — Enable programmatic construction and addition of pre-evaluated trials to studies
- **Target 3: EDF Visualization** — Add empirical distribution function plotting for comparing optimization runs
- **Target 4: Multi-Objective Pareto Front Visualization** — Add Pareto front plotting for multi-objective studies
- **Target 5: Deprecation and Import Infrastructure** — Build internal utilities for API lifecycle management and optional dependency handling

---

## Target 1: Hyperparameter Importance Module Overhaul

The current hyperparameter importance module relies on the external `fanova` package (which itself depends on `ConfigSpace` and `pyrfr`) for its fANOVA evaluator. This creates a heavy dependency chain that is difficult to install. We plan to replace this with a built-in implementation that only requires scikit-learn, add configurable parameters to the evaluator, make it the default evaluator, and introduce a new visualization function for plotting importances.

A user should be able to assess parameter importances with a single call:
```python
importances = get_param_importances(study)  # uses fANOVA by default now
fig = plot_param_importances(study)  # new visualization
```

### Requirements

1. **Built-in `FanovaImportanceEvaluator`**: Rewrite the `FanovaImportanceEvaluator` class in `optuna.importance` (specifically in the submodule `optuna.importance._fanova`). The new implementation should:
   - Use scikit-learn's random forests internally instead of the external `fanova` package
   - Accept keyword-only constructor parameters: `n_trees` (int, default `64`), `max_depth` (int, default `64`), and `seed` (optional int, default `None`)
   - The `evaluate(study, params=None)` method returns an `OrderedDict` mapping parameter names to float importances, sorted in descending order, summing to 1.0
   - Remain importable as `from optuna.importance import FanovaImportanceEvaluator`

2. **Default evaluator change**: Update `optuna.importance.get_param_importances` so that when `evaluator` is `None`, it defaults to `FanovaImportanceEvaluator()` instead of `MeanDecreaseImpurityImportanceEvaluator()`.

3. **Keyword-only `evaluator` parameter**: The `evaluator` parameter of `get_param_importances` must become keyword-only (place `*` before it in the signature). The function signature should be:
   ```python
   def get_param_importances(study, *, evaluator=None, params=None) -> Dict[str, float]
   ```

4. **Remove experimental decorator**: Remove the `@experimental` decorator from `get_param_importances`, `FanovaImportanceEvaluator`, and `MeanDecreaseImpurityImportanceEvaluator` — these are now stable APIs.

5. **`plot_param_importances` visualization**: Add a new function `optuna.visualization.plot_param_importances(study, evaluator=None, params=None)` that:
   - Is importable from `optuna.visualization`
   - Returns a `plotly.graph_objs.Figure` object
   - Takes the same `evaluator` and `params` arguments as `get_param_importances`
   - When given a study with no completed trials, returns an empty figure (no data traces)
   - When given valid trials, returns a figure with one bar trace showing importances
   - Importances in the figure sum to approximately 1.0
   - Supports filtering to specific parameters via the `params` argument
   - Raises `ValueError` when `params` contains names not present in the study

---

## Target 2: Trial Creation API

Currently, trials can only be created inside `study.optimize()`. We plan to add a low-level API for programmatically creating `FrozenTrial` objects and adding them to studies. This enables bootstrapping studies from historical experiment data, or copying trials between studies.

A typical usage would be:
```python
trial = create_trial(params={"x": 2.0}, distributions={"x": UniformDistribution(0, 10)}, value=4.0)
study.add_trial(trial)
```

### Requirements

1. **`create_trial` function**: Add a new function `optuna.trial.create_trial(...)` (also importable as `optuna.create_trial`) that creates a `FrozenTrial` with all keyword-only parameters:
   - `state` (optional `TrialState`, defaults to `TrialState.COMPLETE`)
   - `value` (optional float)
   - `params` (optional dict, defaults to empty dict `{}`)
   - `distributions` (optional dict of `BaseDistribution`, defaults to `{}`)
   - `user_attrs` (optional dict, defaults to `{}`)
   - `system_attrs` (optional dict, defaults to `{}`)
   - `intermediate_values` (optional dict mapping int to float, defaults to `{}`)
   - Returns a `FrozenTrial` instance
   - Sets `number` and `trial_id` to `-1` (placeholder values)
   - Sets `datetime_start` to the current time
   - Sets `datetime_complete` to `datetime_start` if the state is finished, otherwise `None`
   - Validates the trial before returning (e.g., params keys must match distributions keys)

2. **`Study.add_trial` method**: Add a new method `Study.add_trial(trial: FrozenTrial) -> None` that:
   - Validates the trial before adding
   - Adds the trial to the study's storage
   - The trial becomes accessible via `study.trials`
   - Properly assigns trial numbers (first added trial gets number 0, etc.)
   - Works with the study's `best_value` property

---

## Target 3: EDF Visualization

When comparing different search spaces or sampler configurations, it is useful to visualize the empirical distribution function (EDF) of objective values. We plan to add a `plot_edf` function that accepts one or more studies and produces an EDF plot.

A user should be able to compare two search space configurations:
```python
fig = plot_edf([study_narrow, study_wide])
```

### Requirements

1. **`plot_edf` function**: Add `optuna.visualization.plot_edf(study)` that:
   - Is importable from `optuna.visualization`
   - Accepts either a single `Study` or a sequence of `Study` objects
   - Returns a `plotly.graph_objs.Figure` object
   - Only considers completed trials when plotting the EDF
   - When given a study with no completed trials, returns a figure with no data traces (`len(figure.data) == 0`)
   - When given a single study with completed trials, returns a figure with one trace
   - When given multiple studies with completed trials, returns a figure with one trace per study

---

## Target 4: Multi-Objective Pareto Front Visualization

For multi-objective optimization, users need to inspect the Pareto front of optimal trials. We plan to add a `plot_pareto_front` function in the multi-objective visualization submodule.

### Requirements

1. **`plot_pareto_front` function**: Add `optuna.multi_objective.visualization.plot_pareto_front(study, names=None)` that:
   - Is importable from `optuna.multi_objective.visualization`
   - Requires a `MultiObjectiveStudy` as input
   - Returns a `plotly.graph_objs.Figure` object containing exactly one data trace
   - Supports studies with exactly 2 or 3 objectives
   - Raises `ValueError` for studies with 1 or more than 3 objectives
   - When `names` is `None`, uses default axis titles "Objective 0", "Objective 1", etc.
   - When `names` is provided, uses those as axis titles; raises `ValueError` if the length of `names` doesn't match the number of objectives
   - For 2-objective studies: figure data has `x` and `y` attributes; layout has `xaxis.title.text` and `yaxis.title.text`
   - For 3-objective studies: figure data has `x`, `y`, and `z` attributes; layout uses `scene.xaxis.title.text`, `scene.yaxis.title.text`, `scene.zaxis.title.text`
   - Plots only Pareto-optimal trials

---

## Target 5: Deprecation and Import Infrastructure

We need two internal utilities to improve the framework's maintainability: a deprecation decorator for managing API lifecycle (emitting warnings and annotating docstrings), and a deferred import context manager for cleanly handling optional dependencies.

### Requirements

1. **Deprecation decorator** (`optuna._deprecated.deprecated`): Create a new module `optuna/_deprecated.py` providing:
   - A `deprecated(deprecated_version, removed_version=None, name=None, text=None)` decorator
   - `deprecated_version` (str): version when the feature was deprecated (must be a valid semver like `"1.1.0"`)
   - `removed_version` (optional str): version when the feature will be removed. If `None`, computed as `"{major+2}.0.0"` from the deprecated version (e.g., `"1.5.0"` → `"3.0.0"`)
   - `name` (optional str): override name used in the warning message (defaults to the function/class name)
   - `text` (optional str): additional text appended to the docstring deprecation note
   - When applied to a **function**: wrapping it to emit `FutureWarning` on every call, and appending a deprecation note to the docstring
   - When applied to a **class**: wrapping `__init__` to emit `FutureWarning` on instantiation, and appending a deprecation note to the class docstring
   - The docstring deprecation note follows this template, stored as the module-level constant `_DEPRECATION_NOTE_TEMPLATE`. The exact Python string literal is:
     ```python
     _DEPRECATION_NOTE_TEMPLATE = (
         "\n\n.. warning::\n"
         "    Deprecated in v{d_ver}. This feature will be removed in the future. The removal of this\n"
         "    feature is currently scheduled for v{r_ver}, but this schedule is subject to change.\n"
         "    See https://github.com/optuna/optuna/releases/tag/v{d_ver}.\n"
     )
     ```
     When appending to an existing docstring, strip the docstring's trailing whitespace first, then indent the template lines to match the docstring's base indentation (the minimum indentation of non-first, non-empty lines).
   - Raises `ValueError` for invalid version strings (e.g., `"1.1"`, non-string types, or when `deprecated_version > removed_version`)
   - Provides a helper function `_get_removed_version_from_deprecated_version(deprecated_version)` that computes the default removed version

2. **Deferred import context manager** (`optuna._imports.try_import`): Create a new module `optuna/_imports.py` providing:
   - A `try_import()` function that returns a context manager instance
   - Usage pattern:
     ```python
     with try_import() as imports:
         import some_optional_package
     ```
   - If the import succeeds: `imports.is_successful()` returns `True`, `imports.check()` is a no-op
   - If the import raises `ImportError` or `SyntaxError`: the exception is caught and deferred; `imports.is_successful()` returns `False`; calling `imports.check()` raises `ImportError` with an informative message
   - Other exceptions (e.g., `NotImplementedError`) are NOT caught — they propagate normally, and `imports.is_successful()` still returns `True`

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- `FanovaImportanceEvaluator` is the new default evaluator in `get_param_importances`
- Visualization functions return valid `plotly.graph_objs.Figure` objects
- `create_trial` and `Study.add_trial` work together for programmatic trial management
- Deprecation decorator properly emits `FutureWarning` and modifies docstrings
- Deferred import utility properly catches `ImportError` and `SyntaxError`
