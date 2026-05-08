# terminal-bench-canary DO NOT REMOVE


FROM golang:1.21

# Reset proxy envs (docker daemon injects host proxy unreachable from container)
ARG HTTP_PROXY=
ARG HTTPS_PROXY=
ARG http_proxy=
ARG https_proxy=
ENV HTTP_PROXY= HTTPS_PROXY= http_proxy= https_proxy=

WORKDIR /app

# 使用七牛 Go 代理
ENV GOPROXY=https://goproxy.cn,direct

# 使用阿里云镜像源 (Debian)
RUN echo "deb https://mirrors.aliyun.com/debian/ bookworm main contrib non-free non-free-firmware" > /etc/apt/sources.list && \
    echo "deb https://mirrors.aliyun.com/debian/ bookworm-updates main contrib non-free non-free-firmware" >> /etc/apt/sources.list && \
    echo "deb https://mirrors.aliyun.com/debian-security/ bookworm-security main contrib non-free non-free-firmware" >> /etc/apt/sources.list

# Install additional tools
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y \
    python3 \
    python3-pip \
    tmux \
    jq \
    && pip3 install pytest --break-system-packages -i https://pypi.tuna.tsinghua.edu.cn/simple \
    && rm -rf /var/lib/apt/lists/*

# Create required directories
RUN mkdir -p /app /logs/verifier /app/output

# Copy environment files
COPY files/ /app/
