#!/usr/bin/env bash
set -euo pipefail
[[ "${EUID}" -eq 0 ]] || { echo "请用 root 运行" >&2; exit 1; }
cat >/etc/sysctl.d/99-singbox-tuning.conf <<'SYSCTL'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 2097152
net.core.wmem_default = 2097152
SYSCTL
sysctl --system >/dev/null 2>&1 || sysctl -p /etc/sysctl.d/99-singbox-tuning.conf >/dev/null
echo "OK: qdisc=$(sysctl -n net.core.default_qdisc) cc=$(sysctl -n net.ipv4.tcp_congestion_control) rmem=$(sysctl -n net.core.rmem_max) wmem=$(sysctl -n net.core.wmem_max)"
