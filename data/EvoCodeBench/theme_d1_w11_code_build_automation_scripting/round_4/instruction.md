# Round 4: Selective Rebuild and Impact Analysis

Full rebuilds are wasteful when only one package changed. We need a way to rebuild only what's actually affected by a change, and a way to query which packages would be impacted before committing to a rebuild.

## 1. Selective Rebuild

Add `forge build --changed` (works with `-j N` and `--profile`). This command:

1. Identifies every package whose source files, Makefile, or manifest have changed since its last successful build (i.e., cache is invalid).
2. Computes the **transitive reverse dependents** of each changed package -- every package that directly or indirectly depends on a changed package.
3. Builds the union of changed packages and their reverse dependents, in correct dependency order. Packages that are unchanged and have no changed dependency are skipped entirely.

If nothing has changed, print `Everything up to date.` and exit 0.

When packages are rebuilt under `--changed`, only the affected subset appears in the build output. Skipped packages should not produce any output.

`--changed` must compose with `--profile` and `-j`:
- `forge build --changed --profile debug -j 4` rebuilds only affected packages, in debug mode, with parallelism.

## 2. Impact Analysis

Add `forge impact PACKAGE` which prints a list of all packages that would need to be rebuilt if the named package changed. This is the transitive reverse dependency set of the named package, topologically sorted (dependencies before dependents).

Output format: one package name per line. The queried package itself is included as the first line.

Examples:
```
$ forge impact libbase
libbase
libcrypto
libnet
libstore
svc-auth
svc-gateway
svc-worker
svc-scheduler

$ forge impact libnet
libnet
svc-gateway
svc-worker
svc-scheduler

$ forge impact svc-auth
svc-auth
```

## 3. Dependency Path Query

Add `forge deps --why PKG1 PKG2` which finds and prints the shortest dependency path from PKG1 to PKG2. If PKG1 does not depend on PKG2 (directly or transitively), print `No dependency path from PKG1 to PKG2.`

Output format: packages separated by ` -> `:
```
$ forge deps --why svc-auth libbase
svc-auth -> libcrypto -> libbase

$ forge deps --why svc-scheduler libcrypto
svc-scheduler -> libcrypto

$ forge deps --why libbase svc-auth
No dependency path from libbase to svc-auth.
```

If `PKG1` and `PKG2` are the same package, print the package name alone and exit 0.

When multiple shortest paths exist, any one is acceptable.

## 4. Updated CLI

```
Usage: forge <command> [options]

Commands:
  build [--all|--package NAME|--changed] [-j N] [--profile debug|release]
  test  [--all|--package NAME] [--profile debug|release]
  list
  deps  NAME
  deps  --why NAME NAME
  impact NAME
  report
  config generate ENV
  artifact pack NAME [--profile debug|release]
  clean [--all|--package NAME] [--profile debug|release]
  graph [--reverse NAME]
```
