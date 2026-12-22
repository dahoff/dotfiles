# A host for test/apps/test-proxy-tab.sh: sshd, plus what proxy-hub needs
FROM ubuntu:22.04
RUN apt-get update && apt-get install -y openssh-server python3 iproute2 procps \
    && rm -rf /var/lib/apt/lists/*
RUN useradd -m -s /bin/bash testuser && mkdir -p /var/run/sshd /home/testuser/.ssh /home/testuser/.local/bin \
    && chown -R testuser:testuser /home/testuser && chmod 700 /home/testuser/.ssh
CMD ["/usr/sbin/sshd", "-D"]
