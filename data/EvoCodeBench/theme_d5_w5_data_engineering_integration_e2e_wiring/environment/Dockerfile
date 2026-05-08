FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
ENV GOPATH=/go
ENV GOCACHE=/root/.cache/go-build
ENV PATH=/usr/local/go/bin:/go/bin:/usr/local/bin:$PATH
ENV GOFLAGS=-mod=mod
ENV GOTOOLCHAIN=local

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      wget \
      git \
      jq \
      sqlite3 \
      libsqlite3-dev \
      python3 \
      python3-pip \
      build-essential \
      pkg-config \
      unzip \
      tzdata \
      coreutils \
      bsdmainutils \
      gawk \
      file \
  && rm -rf /var/lib/apt/lists/*

# Install Go 1.22 (prefetched tarball via curl; required for build-time only)
RUN curl -fsSL https://golang.org/dl/go1.22.6.linux-amd64.tar.gz -o /tmp/go.tgz \
 && tar -C /usr/local -xzf /tmp/go.tgz \
 && rm /tmp/go.tgz \
 && go version

# yq v4 (for YAML inspection in tests); single static binary
RUN curl -fsSL https://github.com/mikefarah/yq/releases/download/v4.44.3/yq_linux_amd64 -o /usr/local/bin/yq \
 && chmod +x /usr/local/bin/yq \
 && yq --version

WORKDIR /app

# Seed the project with a README describing the CLI the team is building.
COPY app/ /app/

# Prime Go module cache so offline builds work during solve/test.
RUN cd /app \
 && go mod download || true

CMD ["/bin/bash"]
