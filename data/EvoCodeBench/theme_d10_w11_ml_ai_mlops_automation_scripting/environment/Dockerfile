FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
WORKDIR /app

RUN apt-get update && apt-get install -y \
    wget git curl jq bc file \
    && rm -rf /var/lib/apt/lists/*

RUN wget -q https://go.dev/dl/go1.22.5.linux-amd64.tar.gz -O /tmp/go.tar.gz && \
    tar -C /usr/local -xzf /tmp/go.tar.gz && \
    rm /tmp/go.tar.gz
ENV PATH="/usr/local/go/bin:/root/go/bin:${PATH}"
ENV GOPATH="/root/go"
ENV GONOSUMCHECK="*"
ENV GONOSUMDB="*"
ENV GOFLAGS="-mod=mod"

COPY app/ /app/

RUN cd /app && \
    echo 'package main; import _ "gopkg.in/yaml.v3"' > _deps.go && \
    go mod tidy && \
    go mod download && \
    rm _deps.go

RUN find /app/stages -name "*.sh" -exec chmod +x {} \; 2>/dev/null || true
