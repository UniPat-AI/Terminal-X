FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git jq bc file diffutils coreutils \
    && rm -rf /var/lib/apt/lists/*

# Install Go 1.21
RUN curl -fsSL https://go.dev/dl/go1.21.13.linux-amd64.tar.gz | tar -C /usr/local -xz
ENV PATH="/usr/local/go/bin:/root/go/bin:${PATH}"
ENV GOPATH="/root/go"

# Pre-place project scaffolding and specification
COPY app/go.mod /app/go.mod
COPY app/docs/ /app/docs/
