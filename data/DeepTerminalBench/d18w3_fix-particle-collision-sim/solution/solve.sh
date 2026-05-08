#!/bin/bash
# terminal-bench-canary DO NOT REMOVE


set -e
cd /app

# Copy solution files
cp -r /solution/src /app/

# Build
cargo build --release

# Run
./target/release/particle_sim

echo "Solution applied and simulation complete."
