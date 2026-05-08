FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

RUN for i in 1 2 3; do apt-get update && apt-get install -y --fix-missing \
    gcc \
    g++ \
    make \
    python3 \
    && rm -rf /var/lib/apt/lists/* && break || sleep 5; done

WORKDIR /app

COPY app/ /app/
