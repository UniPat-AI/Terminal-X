FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y \
    gcc \
    g++ \
    make \
    python3 \
    python3-pip \
    bc \
    jq \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY app/ /app/

RUN make && ./numsim dense-solve data/sample_matrix.txt data/sample_rhs.txt > /dev/null && echo "Build and smoke test OK"
