# NumeriForge Architecture

## Package Structure

```
numeriforge/
├── main.go          CLI entry point and command handlers
├── engine/
│   ├── engine.go    Core types, registry, parameter helpers
│   ├── montecarlo.go  Monte Carlo experiment backends
│   ├── matrix.go      Matrix decomposition backends
│   ├── ode.go         ODE solver backends
│   └── stats.go       Statistical test backends
├── storage/
│   └── storage.go   Result persistence and indexing
├── compare/
│   └── compare.go   Result comparison logic
├── config/
│   └── config.go    INI configuration parser
└── docs/            Documentation
```

## Data Flow

```
User Input (CLI flags / config file)
    │
    ▼
Config Parser (config/) ──► Parameter List
    │
    ▼
Engine Registry (engine/) ──► Experiment Function
    │
    ▼
Experiment Execution ──► Result{Values, Labels, Metadata}
    │
    ▼
Storage (storage/) ──► JSON file + index entry
```

## Key Design Decisions (Legacy)

1. **Global random state**: All stochastic experiments share `engine.GlobalRand`, which is seeded with `time.Now().UnixNano()` at package init. This was originally a simplicity choice but prevents reproducibility.

2. **Flat result format**: Results are plain JSON files with no schema versioning, no checksums, and no provenance metadata.

3. **String-based experiment dispatch**: Experiments are registered by name string in a global map. The registry is populated in `init()` functions.

4. **Parameter passing**: All parameters are `float64` values in a flat list. There is no type safety or validation beyond `RequireParam`.

5. **Comparison**: Only exact float comparison is implemented. The tolerance-based comparison infrastructure exists but is not connected.

## Module Dependencies

```
main
├── engine   (experiment types + execution)
├── storage  (result persistence)
├── compare  (result comparison)
└── config   (configuration parsing)

engine: no internal dependencies
storage: depends on engine (for types)
compare: depends on storage (for StoredResult)
config: depends on engine (for Parameter type)
```

## Build

```bash
cd /app && go build -o numeriforge .
```

Produces a single static binary.
