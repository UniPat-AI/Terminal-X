# flowctl

`flowctl` is an in-house command-line tool the data platform team is building
to wire together small ETL pipelines. Analysts drop a YAML pipeline file onto
disk, point `flowctl run` at it, and get a transformed record stream out the
other side without needing to write bespoke glue every time.

The project lives in `/app/` and is built with Go (module path
`example.com/flowctl`). The binary is produced with `go build -o flowctl
./cmd/flowctl`.

## Scope

The first milestone of `flowctl` focuses on the integration wiring between:

- a single structured **input source** (a file on disk),
- an ordered list of **stages** that reshape each record, and
- a single **output sink** (also a file on disk, or stdout).

Everything runs in-process; there is no daemon, no network, no database.

## Layout

```
/app/
├── go.mod
├── cmd/flowctl/        # CLI entry point
├── internal/...        # pipeline building blocks
└── examples/           # sample pipelines the team uses for smoke tests
```

`examples/` ships a couple of tiny fixtures that predate this milestone. They
are only there so new hires can eyeball the file formats; the production
pipelines use larger files mounted in at runtime.

## Running

```
flowctl run --config path/to/pipeline.yaml
```

The command reads `--config`, opens the input file declared inside, runs each
record through the declared stages, and writes the survivors to the declared
output. A one-line summary is printed to stderr so it can be captured by the
surrounding job scheduler.

## Conventions

- All text is UTF-8.
- Record field names are case-sensitive.
- The tool must be deterministic: the same inputs always produce the same
  bytes on the output, in the same order.
- Empty output is legal (`0` records emitted is a successful run).
