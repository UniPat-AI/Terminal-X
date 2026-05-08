Build a multi-service deployment pipeline orchestrator as a CLI tool at `/app/pipeline.sh`.

The system manages end-to-end build, test, and deploy workflows for a microservices architecture. The project already has a YAML manifest at `/app/pipeline.yaml` and a set of service directories under `/app/services/`. The manifest defines the services, their dependency relationships, and the target environments.

The pipeline orchestrator needs to support the following commands:

**`pipeline.sh validate`** — Parse and validate the manifest. Check for YAML syntax, required service fields (path, build_cmd, test_cmd, port, depends_on, health_endpoint), required environment fields (deploy_target, health_check_port, max_replicas), no duplicate port assignments, no circular dependencies, and all `depends_on` references point to defined services. Print `VALID` on success, or `ERROR: <description>` with the first error found.

**`pipeline.sh order`** — Print the topologically-sorted build/deploy order, one service per line, respecting `depends_on`. When multiple services could go next (same topological level), sort them alphabetically.

**`pipeline.sh build [--service NAME] [--parallel]`** — Simulate building services. Without `--service`, build all in dependency order. With `--service NAME`, build only that service plus its transitive dependencies. Each successful build creates a build artifact at `<service_path>/build/artifact.txt` containing `<service_name>:<epoch_seconds>:built`. Print `BUILD <service_name> OK` per service, or `BUILD <service_name> FAIL: <reason>` if the service path doesn't exist.

With `--parallel`, instead of building, output parallelizable build waves — each line lists comma-separated services (alphabetically sorted within each wave) that can be built concurrently. Services in the same wave have no dependencies on each other within the set being built. When both `--service` and `--parallel` are specified, output waves restricted to the named service and its transitive dependencies.

**`pipeline.sh test [--service NAME] [--fail-fast]`** — Simulate running tests. Without `--service`, test all services in dependency order. With `--service`, test only the named service. A test passes if the service's `build/artifact.txt` exists. Print `TEST <service_name> PASS` or `TEST <service_name> FAIL: not built`. With `--fail-fast`, stop at the first failure. The test command records results internally so that `deploy` can later verify which services have passing tests.

**`pipeline.sh deploy <environment> [--service NAME] [--dry-run]`** — Deploy services to a target environment. Validates the environment exists, then for each service checks that it has a recorded passing test result (from the most recent `test` run for that service). Deploys in dependency order. With `--service NAME`, deploy only that service plus its transitive dependencies. With `--dry-run`, print `DRY-RUN deploy to <env>:` followed by `  Would deploy <service>` lines without actually deploying. On successful deploy, print `DEPLOY <service_name> -> <environment> OK`. If a service's tests haven't passed, print `DEPLOY <service_name> -> <environment> FAIL: tests not passing`. Deployment state must persist so that `status` and `rollback` commands work.

**`pipeline.sh status [<environment>]`** — Without an environment argument, print one line per environment: `<environment>: <count> services deployed`. With an environment argument, print per-service detail sorted alphabetically: `<service_name>: <version> (deployed at <ISO8601_UTC_timestamp>)` where version is the full content of the service's build artifact (e.g., `api-gateway:1713500000:built`).

**`pipeline.sh rollback <environment> <service_name>`** — Remove a service's deployment from an environment. Rollback operates purely on recorded deployment state, not on the manifest — if no deployment record exists for the given environment (whether or not it appears in the manifest), the service is considered not deployed. Print `ROLLBACK <service_name> from <environment> OK` on success. Print `ROLLBACK <service_name> from <environment> FAIL: not deployed` if the service is not currently deployed in that environment.

**`pipeline.sh graph [--format dot|text]`** — Visualize the dependency graph. `--format text` (default) shows a tree rooted at services with no dependencies. Each root's children are the services that directly list it in their `depends_on`. The tree is expanded depth-first, children sorted alphabetically at each level, with 2-space indentation per depth level. A service that appears under multiple parents is shown at each occurrence (full tree expansion of the DAG). `--format dot` outputs Graphviz DOT format with edges from dependency to dependent.

For the sample manifest, `graph --format text` output would be:
```
api-gateway
  order-service
    analytics-service
    notification-service
  user-service
    analytics-service
    order-service
      analytics-service
      notification-service
```

All error cases must output a message starting with `ERROR:`. The tool should manage its own internal state however it sees fit — the observable contract is the stdout output of each command plus the build artifacts.
