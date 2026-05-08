`/app` contains `forgekit`, our internal bash-based build orchestrator for a monorepo of eight C packages -- four libraries (`libbase`, `libcrypto`, `libnet`, `libstore`) and four services (`svc-auth`, `svc-gateway`, `svc-worker`, `svc-scheduler`). The `./forge` CLI handles dependency resolution, build ordering, caching, artifact packaging, deployment config generation from templates, and build reporting. Package metadata lives in `package.forge` manifest files using a section-based key-value format.

We have been hitting a number of reliability problems and need the tool stabilized before we start modernizing it:

1. **Circular dependency detection is missing.** If someone introduces a dependency cycle, `forge build` enters an infinite loop instead of detecting it. It should detect cycles and exit with a non-zero status, printing an error message that names every package in the cycle.

2. **Incremental builds don't propagate through the dependency graph.** Rebuilding `libbase` does not trigger rebuilds of `libcrypto`, `libstore`, or anything else downstream. The cache only looks at each package's own source timestamps. It needs to also invalidate a package when any of its transitive dependencies has been rebuilt more recently than the package's own last-build timestamp.

3. **The builder only injects include and library paths for direct dependencies, not transitive ones.** No current build fails because of this -- no public header currently exposes a transitive type -- but it must be fixed proactively. Every package's `FORGE_CFLAGS` and `FORGE_LIBS` should include paths for the full transitive dependency closure, not just direct dependencies.

4. **Artifact tarballs lack dependency metadata.** `forge artifact pack <name>` creates a tarball of `build/` output but nothing else. Each artifact should additionally include a `deps.manifest` file inside that packaged build directory, so after extracting the tarball the file is available at `build/deps.manifest`. The file should contain one `<dep_name>=<dep_version>` entry per line for every direct dependency, so deployment tooling can verify version compatibility across artifacts. Packages with no direct dependencies should still include an empty `build/deps.manifest`.

5. **Build reports truncate long package names.** `forge report` cuts any name longer than 12 characters (e.g. "svc-scheduler" appears as "svc-schedule"). All package names should be displayed in full with proper column alignment.

6. **Config generation cannot handle nested variable references.** `forge config generate ENV` does simple `${VAR}` substitution, but templates also use patterns like `${REGION_${ENV}}` where the inner variable needs to be resolved first. The substitution engine should resolve nested references iteratively until no unresolved references remain or a maximum depth is reached.

7. **The manifest parser drops backslash continuation lines.** A value ending with `\` should be joined with the following line (backslash and leading whitespace on the continuation line stripped). Currently the trailing backslash is kept verbatim and continuation lines are silently ignored.

The test suite in `tests/run_tests.sh` has partial coverage with `TODO` markers where tests are missing. Fix all seven issues above and then fill in every `TODO` test case. Add thorough coverage for the fixed behaviors -- think carefully about what could go wrong and test accordingly.
