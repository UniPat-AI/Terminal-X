FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
ENV TZ=UTC

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    wget \
    git \
    make \
    bash \
    coreutils \
    util-linux \
    jq \
    xz-utils \
    python3 \
    python3-pip \
    procps \
    tzdata \
 && rm -rf /var/lib/apt/lists/*

# Install Go toolchain (pinned).
ENV GO_VERSION=1.22.5
RUN set -eux; \
    arch="$(uname -m)"; \
    case "$arch" in \
      x86_64) goarch=amd64 ;; \
      aarch64) goarch=arm64 ;; \
      *) echo "unsupported arch $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${goarch}.tar.gz" -o /tmp/go.tgz; \
    tar -C /usr/local -xzf /tmp/go.tgz; \
    rm /tmp/go.tgz

ENV PATH=/usr/local/go/bin:/root/go/bin:$PATH
ENV GOPATH=/root/go
ENV GOFLAGS=-mod=mod
ENV GOPROXY=https://proxy.golang.org,direct
ENV CGO_ENABLED=0

WORKDIR /app

# Starter project files (visible to the agent from round 1).
COPY app/ /app/

# Pre-warm the Go module cache and produce go.sum so solve/test can run offline.
# Build a throwaway binary that imports yaml.v3 so all extracted module sources
# land in $GOPATH/pkg/mod. After the warmup succeeds, remove the throwaway files
# but keep go.mod / go.sum so later offline builds see a consistent module graph.
RUN cd /app \
 && cp go.mod .go.mod.original \
 && mkdir -p .modwarmup \
 && printf 'package main\nimport (\n\t"fmt"\n\t"gopkg.in/yaml.v3"\n)\nfunc main() { var n yaml.Node; fmt.Println(n.Kind) }\n' > .modwarmup/main.go \
 && go mod tidy \
 && go build -o /tmp/modwarmup_bin ./.modwarmup \
 && go mod download all \
 && rm -rf .modwarmup /tmp/modwarmup_bin \
 && mv .go.mod.original go.mod \
 && test -f go.sum

# Module proxy disabled after the warmup; runtime builds must use the cache.
ENV GOPROXY=off
