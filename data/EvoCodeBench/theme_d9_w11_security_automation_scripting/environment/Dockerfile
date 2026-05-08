FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
WORKDIR /app

RUN apt-get update && apt-get install -y \
    golang-go \
    git \
    curl \
    jq \
    bc \
    make \
    gcc \
    sqlite3 \
    libsqlite3-dev \
    openssl \
    netcat-openbsd \
    iputils-ping \
    iproute2 \
    coreutils \
    diffutils \
    findutils \
    gawk \
    sed \
    grep \
    python3 \
    python3-pip \
    && rm -rf /var/lib/apt/lists/*

ENV GOPATH=/root/go
ENV PATH=$PATH:/usr/local/go/bin:/root/go/bin
