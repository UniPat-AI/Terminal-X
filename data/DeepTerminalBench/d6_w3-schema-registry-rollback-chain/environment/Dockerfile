FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    asciinema \
    ca-certificates \
    git \
    golang-go \
    tmux \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY starter/ /app/
