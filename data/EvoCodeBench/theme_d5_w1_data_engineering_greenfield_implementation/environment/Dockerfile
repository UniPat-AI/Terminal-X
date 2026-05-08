FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
ENV GOPATH=/root/go
ENV GOBIN=/root/go/bin
ENV PATH=/usr/local/go/bin:/root/go/bin:/usr/local/bin:/usr/bin:/bin

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        wget \
        git \
        jq \
        xz-utils \
        python3 \
        python3-pip \
        tar \
        make \
        gcc \
        pkg-config \
    && rm -rf /var/lib/apt/lists/*

# Install Go 1.22 (stable, supports all needed stdlib)
RUN curl -fsSL https://go.dev/dl/go1.22.10.linux-amd64.tar.gz -o /tmp/go.tgz \
    && tar -C /usr/local -xzf /tmp/go.tgz \
    && rm /tmp/go.tgz

# Pre-create GOPATH
RUN mkdir -p /root/go/bin /root/go/pkg /root/go/src

WORKDIR /app
