FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
WORKDIR /app

RUN for i in 1 2 3 4 5; do \
      apt-get update && apt-get install -y \
        curl git build-essential jq python3 xxd \
      && break || sleep 10; \
    done && rm -rf /var/lib/apt/lists/*

# Install Go 1.22
RUN curl -fsSL https://go.dev/dl/go1.22.2.linux-amd64.tar.gz | tar -C /usr/local -xz
ENV PATH="/usr/local/go/bin:/root/go/bin:${PATH}"
ENV GOPATH="/root/go"

# Copy initial project files (spec docs, go.mod, AGENTS.md)
COPY app/ /app/
