#!/usr/bin/env bash
set -euo pipefail
[[ "${EUID}" -eq 0 ]] || { echo "请用 root 运行" >&2; exit 1; }
read -r -p "确认卸载 sing-box、订阅服务与 sb？输入 YES 继续: " ans
[[ "${ans}" == "YES" ]] || { echo "已取消。"; exit 0; }
read -r -p "卸载前是否备份 /etc/s-box 到 /root/？[Y/n]: " bak_ans
if [[ ! "${bak_ans}" =~ ^[Nn]$ && -d /etc/s-box ]]; then
  BAK="/root/s-box-backup-$(date +%Y%m%d-%H%M%S)"
  cp -a /etc/s-box "${BAK}" && chmod 700 "${BAK}" && echo "已备份 -> ${BAK}"
fi
systemctl stop sing-box.service sbox-sub.service 2>/dev/null || true
systemctl disable sing-box.service sbox-sub.service 2>/dev/null || true
rm -f /etc/systemd/system/sing-box.service /etc/systemd/system/sbox-sub.service
systemctl daemon-reload
command -v crontab >/dev/null 2>&1 && (crontab -l 2>/dev/null | grep -vF "/usr/local/sbin/update-srs.py" || true) | crontab -
python3 - <<'PY_CLEAN_NAT'
import json, pathlib, shlex, shutil, subprocess
sb_p = pathlib.Path("/etc/s-box/sb.json")
if not sb_p.exists(): raise SystemExit(0)
hy_port = next((str(ib.get("listen_port")) for ib in json.loads(sb_p.read_text("utf-8")).get("inbounds", []) if ib.get("type") == "hysteria2"), None)
if not hy_port: raise SystemExit(0)
for cmd in ("iptables",):
    if not shutil.which(cmd): continue
    for ln in subprocess.run([cmd, "-t", "nat", "-S", "PREROUTING"], capture_output=True, text=True).stdout.splitlines():
        if "REDIRECT" in ln and f"--to-ports {hy_port}" in ln:
            toks = shlex.split(ln)
            if toks and toks[0] == "-A":
                toks[0] = "-D"
                subprocess.run([cmd, "-t", "nat"] + toks, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
if shutil.which("netfilter-persistent"):
    subprocess.run(["netfilter-persistent", "save"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
PY_CLEAN_NAT
rm -rf /etc/s-box /root/websbox /opt/srs
rm -f /usr/bin/sb /usr/local/sbin/sub-server.py /usr/local/sbin/pick_sni.py /usr/local/sbin/update-srs.py /etc/srs-sources.json /etc/sysctl.d/99-singbox-tuning.conf /var/log/update-srs.log
sysctl --system >/dev/null 2>&1 || true
echo "OK: 已卸载完成。"
