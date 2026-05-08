FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    python3 \
    python3-pip \
    python3-venv \
    git \
    tmux \
    asciinema \
    && rm -rf /var/lib/apt/lists/*

RUN pip3 install uv

RUN uv pip install --system --no-cache-dir pyyaml pytest

WORKDIR /app

RUN mkdir -p /app/repo

COPY repo/ /app/repo/

ENV PYTHONPATH=/app/repo
