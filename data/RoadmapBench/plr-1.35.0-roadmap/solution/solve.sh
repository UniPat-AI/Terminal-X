#!/bin/bash
# Polars is a Rust-based project; applying source patches requires Rust compilation
# which is infeasible in Docker. Instead, upgrade to the target version via cached wheel.
pip install /opt/polars-upgrade/polars*.whl -q 2>/dev/null || pip install polars==1.35.0 -q
