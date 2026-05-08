# NumeriForge Legacy API Reference

## Overview

NumeriForge is a command-line scientific numerical experiment platform. It runs predefined experiment types, stores results, and provides comparison capabilities.

## CLI Interface

### `numeriforge run`

Executes a numerical experiment and stores the result.

```
numeriforge run --experiment <name> [--param key=value ...] [--output-dir <dir>] [--config <file>]
```

**Flags:**
- `--experiment <name>`: Required. The experiment type to run.
- `--param key=value`: Experiment-specific parameters. Can be repeated.
- `--output-dir <dir>`: Directory for storing results (default: `./results`).
- `--config <file>`: INI-style configuration file.

**Output:** Prints experiment name, result ID, and all computed values to stdout.

### `numeriforge compare`

Compares two stored experiment results.

```
numeriforge compare <id1> <id2> --store-dir <dir> [--mode exact|tolerance] [--abs-tol <val>] [--rel-tol <val>]
```

**Flags:**
- `--store-dir <dir>`: Directory containing stored results.
- `--mode exact|tolerance`: Comparison mode (default: `exact`).
- `--abs-tol <val>`: Absolute tolerance (only for tolerance mode).
- `--rel-tol <val>`: Relative tolerance (only for tolerance mode).

**Exit codes:** 0 if results match, 1 if they differ.

**Known issue:** The `exact` mode uses strict float equality which is unsuitable for scientific results with floating-point rounding. The `tolerance` mode is defined but not yet implemented.

### `numeriforge list`

Lists stored experiment results.

```
numeriforge list [--experiment <name>] [--store-dir <dir>]
```

### `numeriforge export`

Exports a result to JSON or CSV format.

```
numeriforge export <id> --store-dir <dir> [--format json|csv]
```

### `numeriforge verify`

Verifies result integrity. **Not yet implemented.**

```
numeriforge verify <id> --store-dir <dir>
```

## Experiment Types

### Monte Carlo Experiments

| Name | Description | Parameters |
|------|-------------|------------|
| `mc-estimate-pi` | Estimates pi via circle/square method | `samples` |
| `mc-integral` | Numerical integration of sin(x)*exp(-x^2/2) | `samples`, `lower_bound`, `upper_bound` |
| `mc-importance-sampling` | Importance sampling with Gaussian proposal | `samples`, `lower_bound`, `upper_bound`, `proposal_mean`, `proposal_std` |

### Matrix Experiments

| Name | Description | Parameters |
|------|-------------|------------|
| `matrix-lu-decompose` | LU decomposition with partial pivoting | `size`, `scale` |
| `matrix-qr-decompose` | QR decomposition via modified Gram-Schmidt | `rows`, `cols`, `scale` |
| `matrix-eigenvalue` | Dominant eigenvalue via power iteration | `size`, `scale`, `iterations` |

### ODE Solver Experiments

| Name | Description | Parameters |
|------|-------------|------------|
| `ode-euler` | Forward Euler method | `system_index`, `t_end`, `steps` |
| `ode-rk4` | Classic 4th-order Runge-Kutta | `system_index`, `t_end`, `steps` |
| `ode-system` | RK4 with noise injection | `system_index`, `t_end`, `steps`, `noise_amplitude` |

**ODE Systems (by index):**
- 0: Exponential decay (dy/dt = -0.5y)
- 1: Harmonic oscillator
- 2: Lorenz system (sigma=10, rho=28, beta=8/3)
- 3: Van der Pol oscillator (mu=1)
- 4: Stiff decay equation

### Statistical Test Experiments

| Name | Description | Parameters |
|------|-------------|------------|
| `stats-ttest` | Welch's two-sample t-test | `n1`, `n2`, `mean1`, `mean2`, `std1`, `std2` |
| `stats-chi-squared` | Chi-squared goodness-of-fit | `n_categories`, `n_observations` |
| `stats-ks-test` | Two-sample Kolmogorov-Smirnov test | `n1`, `n2`, `dist1_mean`, `dist1_std`, `dist2_mean`, `dist2_std` |

## Result Storage Format

Results are stored as JSON files in per-experiment subdirectories under the output directory:

```
results/
├── index.txt
├── mc-estimate-pi/
│   └── mc-estimate-pi_20240101_120000.json
└── matrix-lu-decompose/
    └── matrix-lu-decompose_20240101_120100.json
```

Each result JSON contains:
- `id`: Unique identifier
- `experiment_name`: Experiment type
- `timestamp`: ISO 8601 timestamp
- `parameters`: Input parameters
- `values`: Computed numerical values
- `labels`: Human-readable labels for values
- `metadata`: Key-value pairs with method details

**Known limitation:** Results do not include integrity checksums. There is no way to verify that stored values have not been corrupted or tampered with.

## Configuration File Format

INI-style configuration:

```ini
experiment = mc-estimate-pi
output_dir = ./results
param.samples = 100000
```

## Known Issues

1. **Non-reproducible results**: All stochastic experiments use a global random number generator seeded with the current time. Running the same experiment twice will produce different results. There is no `--seed` parameter.

2. **Broken comparison**: The `exact` comparison mode uses strict float equality (`==`), which almost always reports mismatches for scientific computations due to floating-point rounding. The `tolerance` mode is defined in the code but not implemented.

3. **No integrity verification**: Results are stored without checksums. The `verify` command is a stub.

4. **No environment tracking**: There is no record of the runtime environment (Go version, OS, architecture, CPU features) that produced a result. This makes cross-platform reproducibility impossible to verify.
