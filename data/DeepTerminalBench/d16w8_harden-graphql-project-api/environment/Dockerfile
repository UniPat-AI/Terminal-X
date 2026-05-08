# Terminal-Bench Canary String, DO NOT REMOVE:
# terminal-bench-canary-9f8e7d6c

FROM node:20

WORKDIR /app

# Use Alibaba Cloud mirror for Debian
RUN echo "deb http://mirrors.aliyun.com/debian/ bookworm main contrib non-free non-free-firmware" > /etc/apt/sources.list && \
    echo "deb http://mirrors.aliyun.com/debian/ bookworm-updates main contrib non-free non-free-firmware" >> /etc/apt/sources.list && \
    echo "deb http://mirrors.aliyun.com/debian-security/ bookworm-security main contrib non-free non-free-firmware" >> /etc/apt/sources.list

# Install Python and pytest
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y \
    python3 \
    python3-pip \
    tmux \
    curl \
    lsof \
    psmisc \
    procps \
    && rm -rf /var/lib/apt/lists/*

RUN pip3 install pytest requests --break-system-packages -i https://mirrors.aliyun.com/pypi/simple

# Use NPM Taobao mirror
RUN npm config set registry https://registry.npmmirror.com

# Create required directories
RUN mkdir -p /app /logs/verifier /app/output

# Copy environment files
COPY files/ /app/

# Install Node.js dependencies
RUN cd /app && npm install --legacy-peer-deps
