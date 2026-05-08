FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y \
    golang-go \
    build-essential \
    netcat-openbsd \
    curl \
    jq \
    iproute2 \
    net-tools \
    procps \
    socat \
    iptables \
    dnsutils \
    python3 \
    bc \
    tcpdump \
    nmap \
    lsof \
    strace \
    && rm -rf /var/lib/apt/lists/*

ENV GOPATH=/root/go
ENV PATH=$PATH:/root/go/bin:/usr/local/go/bin

# Pre-cache Go dependency for TOML parsing (needed offline)
RUN mkdir -p /tmp/gomod-cache && cd /tmp/gomod-cache && \
    go mod init temp && \
    go get github.com/BurntSushi/toml@v1.3.2 && \
    rm -rf /tmp/gomod-cache

WORKDIR /app

# Copy starting project files
COPY go.mod /app/go.mod
COPY go.sum /app/go.sum
COPY config/ /app/config/

# Pre-download module into cache
RUN cd /app && go mod download 2>/dev/null || true
