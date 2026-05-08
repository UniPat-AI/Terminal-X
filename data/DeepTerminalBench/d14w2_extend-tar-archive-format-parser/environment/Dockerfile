# terminal-bench-canary DO NOT REMOVE

FROM rust:1.75

WORKDIR /app

# Use Tsinghua mirrors for Debian bookworm (HTTP to avoid cert issues)
RUN rm -f /etc/apt/sources.list.d/ubuntu.sources && \
    echo "deb http://mirrors.aliyun.com/debian/ bookworm main contrib" > /etc/apt/sources.list && \
    echo "deb http://mirrors.aliyun.com/debian/ bookworm-updates main contrib" >> /etc/apt/sources.list && \
    echo "deb http://mirrors.aliyun.com/debian-security bookworm-security main contrib" >> /etc/apt/sources.list

RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y \
    python3 \
    python3-pip \
    python3-pytest \
    tmux \
    && rm -rf /var/lib/apt/lists/*

# Create required directories
RUN mkdir -p /app /logs/verifier /app/output

# Copy environment files
COPY files/ /app/
