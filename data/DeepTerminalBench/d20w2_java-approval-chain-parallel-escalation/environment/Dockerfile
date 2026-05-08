# Terminal-Bench Canary String, DO NOT REMOVE:
# terminal-bench-canary-9f2a3c7e

FROM eclipse-temurin:17-jdk

# Reset proxy envs (docker daemon injects host proxy unreachable from container)
ARG HTTP_PROXY=
ARG HTTPS_PROXY=
ARG http_proxy=
ARG https_proxy=
ENV HTTP_PROXY= HTTPS_PROXY= http_proxy= https_proxy=

WORKDIR /app

# Ubuntu 24.04 noble-based: remove default sources and use Tsinghua HTTP mirror
RUN rm -f /etc/apt/sources.list.d/ubuntu.sources && \
    echo "deb http://mirrors.tuna.tsinghua.edu.cn/ubuntu/ noble main restricted universe multiverse" > /etc/apt/sources.list && \
    echo "deb http://mirrors.tuna.tsinghua.edu.cn/ubuntu/ noble-updates main restricted universe multiverse" >> /etc/apt/sources.list && \
    echo "deb http://mirrors.tuna.tsinghua.edu.cn/ubuntu/ noble-security main restricted universe multiverse" >> /etc/apt/sources.list

# Install additional tools
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y \
    python3 \
    python3-pip \
    python3-pytest \
    tmux \
    jq \
    wget \
    && rm -rf /var/lib/apt/lists/*

RUN pip3 config set global.index-url http://pypi.tuna.tsinghua.edu.cn/simple && \
    pip3 config set global.trusted-host pypi.tuna.tsinghua.edu.cn

# Create required directories
RUN mkdir -p /app /logs/verifier /app/output /app/src/lib /app/classes

# Copy environment files
COPY files/ /app/

# Download Gson library
RUN wget -q "https://repo1.maven.org/maven2/com/google/code/gson/gson/2.10.1/gson-2.10.1.jar" -O /app/src/lib/gson-2.10.1.jar || \
    wget -q "http://mirrors.tuna.tsinghua.edu.cn/maven2/com/google/code/gson/gson/2.10.1/gson-2.10.1.jar" -O /app/src/lib/gson-2.10.1.jar || true

# Build the existing Java code
RUN cd /app/src && javac -cp "lib/*" -d ../classes main/java/approval/*.java || true
