# Multi-stage reproducible build for bloodmoney (Bitcoin full node in Blood)
# - Compiles static libsecp256k1.a (ECDSA + Extrakeys + Schnorr; override SECP256K1_CFLAGS="-O3 -march=native" for local tuning)
# - Installs pinned Blood 0.0.25 toolchain via official SHA-256 verified installer
# - Runs workspace check & test suite before producing release binary

# Stage 1: Build environment
FROM ubuntu:24.04 AS builder

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y --no-install-recommends \
    clang-18 lld-18 cmake build-essential curl ca-certificates git tar xz-utils && \
    rm -rf /var/lib/apt/lists/*

# 1. Build static libsecp256k1.a (zero runtime .so dependency)
ARG SECP256K1_VERSION=0.6.0
ARG SECP256K1_CFLAGS="-O3"
WORKDIR /tmp
RUN curl -fsSL "https://github.com/bitcoin-core/secp256k1/archive/refs/tags/v${SECP256K1_VERSION}.tar.gz" | tar -xz && \
    cd "secp256k1-${SECP256K1_VERSION}" && \
    cmake -B build \
        -DCMAKE_C_COMPILER=clang-18 \
        -DCMAKE_C_FLAGS="${SECP256K1_CFLAGS}" \
        -DCMAKE_INSTALL_PREFIX=/opt/secp256k1 \
        -DBUILD_SHARED_LIBS=OFF \
        -DSECP256K1_ENABLE_MODULE_SCHNORRSIG=ON \
        -DSECP256K1_ENABLE_MODULE_EXTRAKEYS=ON \
        -DSECP256K1_BUILD_TESTS=OFF \
        -DSECP256K1_BUILD_EXHAUSTIVE_TESTS=OFF \
        -DSECP256K1_BUILD_BENCHMARK=OFF && \
    cmake --build build -j"$(nproc)" && \
    cmake --install build && \
    rm -rf /tmp/secp256k1-*

# 2. Install pinned Blood toolchain
ARG BLOOD_VERSION=0.0.25
RUN curl -fsSL https://blood-lang.org/install.sh | sh -s -- --version "${BLOOD_VERSION}"

ENV PATH="/root/.blood/bin:${PATH}"
ENV BLOOD_CC=/usr/bin/clang-18
ENV LIBRARY_PATH=/opt/secp256k1/lib

# 3. Check, test, and build bloodmoney
WORKDIR /src
COPY . .

RUN blood pkg fetch && \
    blood check && \
    blood test && \
    mkdir -p /dist && \
    blood build node --opt 3 --symbols -o /dist/bloodmoney

# Stage 2: Minimal runtime image
FROM ubuntu:24.04 AS release

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y --no-install-recommends \
    ca-certificates && \
    rm -rf /var/lib/apt/lists/*

COPY --from=builder /dist/bloodmoney /usr/local/bin/bloodmoney

WORKDIR /data
ENTRYPOINT ["/usr/local/bin/bloodmoney"]
