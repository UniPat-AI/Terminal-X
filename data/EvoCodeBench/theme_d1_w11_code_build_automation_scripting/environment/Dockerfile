FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
    gcc \
    make \
    libc6-dev \
    coreutils \
    findutils \
    tar \
    gzip \
    sed \
    gawk \
    jq \
    diffutils \
    procps \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY app/ /app/

RUN chmod +x /app/forge
