#!/bin/bash
cd /app

# Apply source-only changes (exclude Cargo.toml to avoid pulling new dev-deps
# that resolve to versions requiring Rust > 1.82)
git apply --exclude=Cargo.toml /solution/changes.patch

# Apply essential Cargo.toml changes manually:
# 1. bitflags 1.3 -> 2.3 (API changed: union/difference are const fn in 2.x)
# 2. Add paste = "1.0" (used by stylize macros)
# 3. Add indoc = "2.0" as dep (moved from dev-dep; used in assert_buffer_eq macro)
# 4. Add serde feature flag for bitflags 2.x compatibility
python3 << 'PYEOF'
import re

with open("Cargo.toml", "r") as f:
    content = f.read()

# 1. bitflags 1.3 -> 2.3
content = content.replace('bitflags = "1.3"', 'bitflags = "2.3"')

# 2. Add paste and indoc to [dependencies] (after cassowary line)
content = content.replace(
    'cassowary = "0.3"\n',
    'cassowary = "0.3"\nindoc = "2.0"\npaste = "1.0"\n'
)

# 3. Add serde feature for bitflags 2.x compatibility
content = content.replace(
    'macros = []\n',
    'macros = []\nserde = ["dep:serde", "bitflags/serde"]\n'
)

with open("Cargo.toml", "w") as f:
    f.write(content)
PYEOF

# Download bitflags 2.4.2 .crate file directly into the cargo registry cache.
# The sparse index (built into the image) knows about bitflags up to 2.4.2.
# The .crate itself wasn't pre-cached (the Dockerfile's pre-fetch step failed silently).
# Using static.crates.io (CDN, globally accessible) instead of cargo fetch to avoid
# also fetching time-core 0.1.8 which requires edition2024 (Rust 1.85+).
CACHE_DIR="/usr/local/cargo/registry/cache/index.crates.io-6f17d22bba15001f"
if [ ! -f "${CACHE_DIR}/bitflags-2.4.2.crate" ]; then
    curl -sL --max-time 30 \
        "https://static.crates.io/crates/bitflags/2.4.2/download" \
        -o "${CACHE_DIR}/bitflags-2.4.2.crate" 2>/dev/null || true
fi

# unicode-segmentation 1.13.2 declares rust-version = "1.85" but compiles fine on 1.82.
# Use --ignore-rust-version to skip the MSRV check.
CARGO_NET_OFFLINE=true cargo build --ignore-rust-version -q 2>/dev/null || true
