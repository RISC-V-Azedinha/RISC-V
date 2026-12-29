# Ambiente de desenvolvimento do SoC RISC-V e da CI
# (Ubuntu 26.04: GHDL 5, riscv64-unknown-elf-gcc 14 com picolibc, Python 3.14). A instalação local no
# Ubuntu 24.04 (GHDL 4.1, GCC 13.2, Python 3.12) continua suportada: os testes passam nas duas.
# O Vivado não entra aqui: a síntese roda no hospedeiro (ver docs/desenvolvimento/contribuindo.md).
FROM ubuntu:26.04

# Evitar prompts interativos durante a instalação
ENV DEBIAN_FRONTEND=noninteractive

# GHDL, toolchain RISC-V com picolibc, Python e utilitários. A imagem também é a da CI (ghcr.io/risc-v-azedinha/
# riscv-dev, construída pelo .github/workflows/ci.yml quando este arquivo ou os requirements mudam): os limites e as
# novas tentativas cobrem os mirrors lentos do Ubuntu
RUN printf 'Acquire::Retries "5";\nAcquire::http::Timeout "30";\nAcquire::https::Timeout "30";\n' \
        > /etc/apt/apt.conf.d/80-retries \
    && apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    git \
    curl \
    ghdl \
    gtkwave \
    python3 \
    python3-pip \
    python3-dev \
    gcc-riscv64-unknown-elf \
    picolibc-riscv64-unknown-elf \
    && rm -rf /var/lib/apt/lists/*

# Dependências Python (simulação, scripts, ferramentas do hospedeiro e documentação).
# O Ubuntu protege o Python do sistema (PEP 668); num container descartável, instalar nele é o mais simples.
COPY requirements.txt /tmp/requirements.txt
COPY docs/requirements.txt /tmp/requirements-docs.txt
RUN pip3 install --no-cache-dir --break-system-packages \
        -r /tmp/requirements.txt -r /tmp/requirements-docs.txt \
        vsg numpy matplotlib

# Prompt colorido
RUN echo "export PS1='\[\033[01;32m\]\u@RISC-V\[\033[00m\]:\[\033[01;34m\]\w\[\033[00m\]\$ '" >> ~/.bashrc

WORKDIR /workspace
