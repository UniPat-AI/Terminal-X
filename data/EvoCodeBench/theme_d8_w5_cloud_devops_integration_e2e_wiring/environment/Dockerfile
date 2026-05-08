FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y \
    bash \
    coreutils \
    git \
    jq \
    curl \
    wget \
    make \
    bc \
    sed \
    gawk \
    findutils \
    procps \
    netcat-openbsd \
    openssl \
    tree \
    uuid-runtime \
    && rm -rf /var/lib/apt/lists/*

RUN apt-get update && apt-get install -y python3 python3-pip && \
    pip3 install pyyaml && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY pipeline.yaml /app/pipeline.yaml
COPY services/ /app/services/
