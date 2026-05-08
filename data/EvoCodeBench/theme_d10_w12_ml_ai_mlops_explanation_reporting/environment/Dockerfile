FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive

RUN (apt-get update || true) && apt-get install -y --no-install-recommends \
    wget curl jq python3 git build-essential ca-certificates bc \
    && rm -rf /var/lib/apt/lists/*

RUN wget -q https://go.dev/dl/go1.22.5.linux-amd64.tar.gz \
    && tar -C /usr/local -xzf go1.22.5.linux-amd64.tar.gz \
    && rm go1.22.5.linux-amd64.tar.gz

ENV PATH="/usr/local/go/bin:/root/go/bin:${PATH}"
ENV GOPATH="/root/go"

WORKDIR /app
COPY app/ /app/
