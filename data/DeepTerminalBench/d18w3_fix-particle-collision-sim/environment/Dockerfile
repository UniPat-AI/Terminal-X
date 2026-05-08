# terminal-bench-canary DO NOT REMOVE


FROM rust:1.75

WORKDIR /app

# 使用 Debian bookworm 镜像源
RUN rm -f /etc/apt/sources.list.d/ubuntu.sources && \
    echo "deb http://mirrors.aliyun.com/debian/ bookworm main" > /etc/apt/sources.list && \
    echo "deb http://mirrors.aliyun.com/debian/ bookworm-updates main" >> /etc/apt/sources.list && \
    echo "deb http://mirrors.aliyun.com/debian-security bookworm-security main" >> /etc/apt/sources.list

RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y \
    python3 \
    python3-pytest \
    tmux \
    && rm -rf /var/lib/apt/lists/*

# Configure crates.io mirror using rsproxy sparse index
RUN mkdir -p $CARGO_HOME && printf '[source.crates-io]\nreplace-with = "rsproxy-sparse"\n\n[source.rsproxy-sparse]\nregistry = "sparse+https://rsproxy.cn/index/"\n\n[net]\ngit-fetch-with-cli = true\n' > $CARGO_HOME/config.toml

# Create required directories
RUN mkdir -p /app /logs/verifier /app/output

# Copy Cargo.toml first for dependency caching
COPY files/Cargo.toml /app/Cargo.toml

# Create dummy main.rs to pre-build dependencies
RUN mkdir -p /app/src && echo 'fn main() {}' > /app/src/main.rs && \
    cd /app && cargo build --release && \
    rm -rf /app/src

# Copy all environment files
COPY files/ /app/
