#!/usr/bin/env bash
set -euo pipefail
GH_REPO="${GH_REPO:-Chaobin8/my-singbox-setup}"
GH_BRANCH="${GH_BRANCH:-main}"

[[ "${EUID}" -eq 0 ]] || { echo "请使用 root 权限运行 install.sh" >&2; exit 1; }
if [[ -d /etc/s-box && "${FORCE:-0}" != "1" ]]; then
  echo "检测到 /etc/s-box 目录已存在，如需重装请运行: curl -fsSL https://raw.githubusercontent.com/${GH_REPO}/${GH_BRANCH}/install.sh | FORCE=1 bash" >&2
  exit 1
fi

ARCH_RAW="$(uname -m)"
case "${ARCH_RAW}" in
  x86_64|amd64) SB_ARCH="amd64" ;;
  aarch64|arm64) SB_ARCH="arm64" ;;
  *) echo "不支持的 CPU 架构: ${ARCH_RAW}" >&2; exit 1 ;;
esac

DL_TMP="$(mktemp -d)"
trap 'rm -rf "${DL_TMP}"' EXIT

echo "[1/7] 安装基础依赖..."
export DEBIAN_FRONTEND=noninteractive
if command -v debconf-set-selections >/dev/null 2>&1; then
  echo "iptables-persistent iptables-persistent/autosave_v4 boolean true" | debconf-set-selections
  echo "iptables-persistent iptables-persistent/autosave_v6 boolean true" | debconf-set-selections
fi
apt-get update -qq
apt-get install -y -qq curl tar openssl python3 python3-yaml ca-certificates cron iptables iptables-persistent netfilter-persistent iproute2

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
fi

if [[ -n "${SCRIPT_DIR}" && -f "${SCRIPT_DIR}/templates/sb.json.tpl" ]]; then
  REPO_DIR="${SCRIPT_DIR}"
else
  if [[ "${GH_REPO}" == *"YOUR_GITHUB_USERNAME"* || "${GH_REPO}" == *"你的GitHub用户名"* || "${GH_REPO}" != */* ]]; then
    echo "请先填好正确的 GitHub 仓库地址: GH_REPO=用户名/仓库名" >&2
    exit 1
  fi
  echo "正在从 GitHub 拉取模板仓库: ${GH_REPO} (${GH_BRANCH})..."
  if [[ -n "${GH_TOKEN:-}" ]]; then
    curl -fL --retry 3 --connect-timeout 15 -H "Authorization: Bearer ${GH_TOKEN}" -H "Accept: application/vnd.github+json" -o "${DL_TMP}/repo.tar.gz" "https://api.github.com/repos/${GH_REPO}/tarball/${GH_BRANCH}"
  else
    curl -fL --retry 3 --connect-timeout 15 -o "${DL_TMP}/repo.tar.gz" "https://codeload.github.com/${GH_REPO}/tar.gz/refs/heads/${GH_BRANCH}"
  fi
  mkdir -p "${DL_TMP}/repo"
  tar -xzf "${DL_TMP}/repo.tar.gz" -C "${DL_TMP}/repo"
  TPL_FOUND="$(find "${DL_TMP}/repo" -maxdepth 3 -path '*/templates/sb.json.tpl' | head -n1)"
  [[ -n "${TPL_FOUND}" ]] || { echo "解压后未找到 templates/sb.json.tpl" >&2; exit 1; }
  REPO_DIR="$(cd "$(dirname "${TPL_FOUND}")/.." && pwd)"
fi
export REPO_DIR

read_meta() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))[sys.argv[2]])' "${REPO_DIR}/config/meta.json" "$1"
}
export SB_VERSION="${SB_VERSION:-$(read_meta sb_version)}"
export SUB_PORT="${SUB_PORT:-$(read_meta sub_port_default)}"
HY2_PORT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["ports"]["hysteria2"])' "${REPO_DIR}/config/meta.json")"
HOP_RANGE="$(read_meta hy2_hop_range)"

if [[ -z "${VPS_IP:-}" ]]; then
  for url in https://api4.ipify.org https://ipv4.icanhazip.com https://ifconfig.me/ip; do
    cand="$(curl -4fsS --max-time 6 "${url}" 2>/dev/null | tr -d '[:space:]' || true)"
    if python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "${cand}" 2>/dev/null; then VPS_IP="${cand}"; break; fi
  done
fi
[[ -n "${VPS_IP:-}" ]] || { echo "无法自动获取 IPv4，请指定 VPS_IP=你的IP" >&2; exit 1; }
export VPS_IP

if [[ -d /etc/s-box && "${FORCE:-0}" == "1" ]]; then
  BAK="/etc/s-box-backup-$(date +%Y%m%d-%H%M%S)"
  cp -a /etc/s-box "${BAK}" && chmod 700 "${BAK}" && echo "已备份旧目录 -> ${BAK}"
fi

mkdir -p /etc/s-box /opt/srs /root/websbox && chmod 755 /opt/srs
echo "[2/7] 下载并安装 sing-box v${SB_VERSION} (${SB_ARCH})..."
curl -fL --retry 3 --connect-timeout 15 -o "${DL_TMP}/sb.tgz" "https://github.com/SagerNet/sing-box/releases/download/v${SB_VERSION}/sing-box-${SB_VERSION}-linux-${SB_ARCH}.tar.gz"
mkdir -p "${DL_TMP}/sb_pkg" && tar -xzf "${DL_TMP}/sb.tgz" -C "${DL_TMP}/sb_pkg"
SB_BIN_FOUND="$(find "${DL_TMP}/sb_pkg" -type f -name sing-box | head -n1)"
[[ -n "${SB_BIN_FOUND}" ]] || { echo "未找到 sing-box 二进制文件" >&2; exit 1; }
install -m 755 "${SB_BIN_FOUND}" /etc/s-box/sing-box
/etc/s-box/sing-box version | head -n1

echo "[3/7] 生成全新凭据、自签证书并渲染模板..."
python3 - <<'PY_DEPLOY'
import base64, ipaddress, json, os, pathlib, re, secrets, shutil, subprocess, urllib.parse, uuid, yaml

repo, sbox_dir = pathlib.Path(os.environ["REPO_DIR"]), pathlib.Path("/etc/s-box")
vps_ip = os.environ["VPS_IP"].strip()
ipaddress.IPv4Address(vps_ip)
sub_port = int(os.environ["SUB_PORT"])
assert 1 <= sub_port <= 65535, f"无效订阅端口: {sub_port}"
meta = json.loads((repo / "config" / "meta.json").read_text("utf-8"))
sb_bin, tls_sni = sbox_dir / "sing-box", meta.get("tls_sni") or "www.bing.com"
reality_sni = meta.get("reality_sni") or "updates.cdn-apple.com"
if os.environ.get("REALITY_SNI", "").strip():
    reality_sni = os.environ["REALITY_SNI"].strip()
    print(f"使用指定伪装域名: {reality_sni}")
else:
    import importlib.util
    spec = importlib.util.spec_from_file_location("pick_sni", repo / "scripts" / "pick_sni.py")
    pick_sni = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(pick_sni)
    reality_sni, _rows = pick_sni.choose(meta)
(sbox_dir / "reality_sni.log").write_text(reality_sni + "\n", encoding="utf-8")
hop_dash = meta["hy2_hop_range"].replace(":", "-")

sub_token, vmess_ws_path = secrets.token_hex(16), "/" + secrets.token_hex(12) + "-vm"
vless_uuid, vmess_uuid, tuic_uuid = str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4())
hy2_pass, hy2_obfs, tuic_pass, anytls_pass, reality_sid = secrets.token_hex(16), secrets.token_hex(16), secrets.token_hex(16), secrets.token_hex(16), secrets.token_hex(8)
reality_sids = [reality_sid, secrets.token_hex(8), secrets.token_hex(4)]
kp = subprocess.check_output([str(sb_bin), "generate", "reality-keypair"], text=True)
reality_priv, reality_pub = re.search(r"PrivateKey:\s*(\S+)", kp).group(1), re.search(r"PublicKey:\s*(\S+)", kp).group(1)

cert_p, key_p = sbox_dir / "cert.pem", sbox_dir / "private.key"
subprocess.run(["openssl", "req", "-x509", "-nodes", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-keyout", str(key_p), "-out", str(cert_p), "-sha256", "-days", "3650", "-subj", f"/CN={tls_sni}", "-addext", f"subjectAltName=DNS:{tls_sni}", "-addext", "basicConstraints=critical,CA:FALSE", "-addext", "keyUsage=critical,digitalSignature,keyEncipherment", "-addext", "extendedKeyUsage=serverAuth"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
key_p.chmod(0o600); cert_p.chmod(0o644)
cert_lines = cert_p.read_text("utf-8").strip().splitlines()
fp_raw = subprocess.check_output(["openssl", "x509", "-noout", "-fingerprint", "-sha256", "-in", str(cert_p)], text=True).strip().split("=", 1)[1].strip().replace(":", "").lower()
fp_clmi = fp_raw.upper() if meta.get("fp_upper", False) else fp_raw
fp_clmi = ":".join(fp_clmi[i:i+2] for i in range(0, len(fp_clmi), 2)) if meta.get("fp_colon", False) else fp_clmi

repl = {"__VPS_IP__": vps_ip, "__SUB_PORT__": str(sub_port), "__SUB_TOKEN__": sub_token, "__VLESS_UUID__": vless_uuid, "__REALITY_PRIVATE_KEY__": reality_priv, "__REALITY_PUBLIC_KEY__": reality_pub, "__REALITY_SHORT_ID__": reality_sid, "__REALITY_SNI__": reality_sni, "__VMESS_UUID__": vmess_uuid, "__VMESS_WS_PATH__": vmess_ws_path, "__HY2_PASSWORD__": hy2_pass, "__HY2_OBFS_PASSWORD__": hy2_obfs, "__TUIC_UUID__": tuic_uuid, "__TUIC_PASSWORD__": tuic_pass, "__ANYTLS_PASSWORD__": anytls_pass, "__CERT_SHA256_FP__": fp_clmi, "__HY2_HOP_RANGE__": meta["hy2_hop_range"], "__HY2_HOP_RANGE_DASH__": hop_dash}
def render(obj):
    if isinstance(obj, dict): return {k: render(v) for k, v in obj.items()}
    if isinstance(obj, list): return [render(v) for v in obj]
    if isinstance(obj, str):
        if obj == "__CERT_PEM_LINES__": return list(cert_lines)
        for k, v in repl.items(): obj = obj.replace(k, v)
    return obj

sb_cfg = render(json.loads((repo / "templates" / "sb.json.tpl").read_text("utf-8")))
# Inject multiple Reality short_ids
for ib in sb_cfg.get("inbounds", []):
    if ib.get("type") == "vless" and ib.get("tls", {}).get("reality"):
        ib["tls"]["reality"]["short_id"] = reality_sids
        break
sbox_cfg = render(json.loads((repo / "templates" / "sbox.json.tpl").read_text("utf-8")))
clmi_cfg = render(yaml.safe_load((repo / "templates" / "clmi.yaml.tpl").read_text("utf-8")))
sb_txt, sbox_txt = json.dumps(sb_cfg, indent=2, ensure_ascii=False) + "\n", json.dumps(sbox_cfg, indent=2, ensure_ascii=False) + "\n"
clmi_txt = yaml.safe_dump(clmi_cfg, allow_unicode=True, sort_keys=False)
for name, txt in [("sb.json", sb_txt), ("sbox.json", sbox_txt), ("clmi.yaml", clmi_txt)]:
    left = sorted(set(re.findall(r"__[A-Z0-9_]+__", txt)))
    if left: raise RuntimeError(f"{name} 仍有未替换占位符: {left}")

(sbox_dir / "sb.json").write_text(sb_txt, "utf-8"); (sbox_dir / "sb.json").chmod(0o600)
(sbox_dir / "sbox.json").write_text(sbox_txt, "utf-8"); (sbox_dir / "sbox.json").chmod(0o644)
(sbox_dir / "clmi.yaml").write_text(clmi_txt, "utf-8"); (sbox_dir / "clmi.yaml").chmod(0o644)
for fn, val in [("server_ip.log", vps_ip), ("server_ipcl.log", vps_ip), ("subport.log", str(sub_port)), ("subtoken.log", sub_token), ("public.key", reality_pub), ("v", str(meta.get("sb_script_v", "custom"))), ("SHA256.txt", fp_raw)]:
    (sbox_dir / fn).write_text(val + "\n", "utf-8")
(sbox_dir / "subtoken.log").chmod(0o600)

tags = {ob.get("type"): ob.get("tag", ob.get("type")) for ob in sbox_cfg.get("outbounds", [])}
p_map, q = meta["ports"], lambda s: urllib.parse.quote(str(s), safe="")
vm_path = (next((ib for ib in sb_cfg.get("inbounds", []) if ib.get("type") == "vmess"), {}).get("transport") or {}).get("path", "")
vl_uri = f"vless://{q(vless_uuid)}@{vps_ip}:{p_map['vless']}?encryption=none&flow=xtls-rprx-vision&security=reality&sni={q(reality_sni)}&fp=chrome&pbk={q(reality_pub)}&sid={q(reality_sid)}&type=tcp&headerType=none#{q(tags.get('vless', 'VLESS'))}"
vm_uri = "vmess://" + base64.b64encode(json.dumps({"v": "2", "ps": tags.get("vmess", "VMess"), "add": vps_ip, "port": str(p_map["vmess"]), "id": vmess_uuid, "aid": "0", "net": "ws", "type": "none", "host": "", "path": vm_path, "tls": "", "sni": ""}, ensure_ascii=False, separators=(",", ":")).encode("utf-8")).decode("ascii")
hy2_uri = f"hysteria2://{q(hy2_pass)}@{vps_ip}:{p_map['hysteria2']}?security=tls&alpn=h3&insecure=0&allowInsecure=0&sni={q(tls_sni)}&pinSHA256={fp_raw}&mport={hop_dash}&obfs=salamander&obfs-password={q(hy2_obfs)}#{q(tags.get('hysteria2', 'Hysteria2'))}"
tu_uri = f"tuic://{q(tuic_uuid)}:{q(tuic_pass)}@{vps_ip}:{p_map['tuic']}?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni={q(tls_sni)}&insecure=0&allowInsecure=0&pinSHA256={fp_raw}#{q(tags.get('tuic', 'TUIC5'))}"
an_uri = f"anytls://{q(anytls_pass)}@{vps_ip}:{p_map['anytls']}?sni={q(tls_sni)}&insecure=0&allowInsecure=0&pinSHA256={fp_raw}#{q(tags.get('anytls', 'AnyTLS'))}"
for fn, val in [("vl_reality.txt", vl_uri), ("vm_ws.txt", vm_uri), ("hy2.txt", hy2_uri), ("tuic5.txt", tu_uri), ("an.txt", an_uri)]:
    (sbox_dir / fn).write_text(val + "\n", "utf-8")
(sbox_dir / "jhsub.txt").write_text("\n".join([vl_uri, vm_uri, hy2_uri, tu_uri, an_uri]) + "\n", "utf-8")

for cfg_name in ("sb.json", "sbox.json"):
    r = subprocess.run([str(sb_bin), "check", "-c", str(sbox_dir / cfg_name)], capture_output=True, text=True)
    if r.returncode != 0: raise RuntimeError(f"sing-box check {cfg_name} 失败:\n{r.stderr or r.stdout}")
yaml.safe_load((sbox_dir / "clmi.yaml").read_text("utf-8"))

wb = pathlib.Path("/root/websbox")
for old in list(wb.iterdir()): shutil.rmtree(old) if old.is_dir() and not old.is_symlink() else old.unlink()
(wb / sub_token).mkdir(parents=True, exist_ok=True)
for fn in ("sbox.json", "clmi.yaml", "jhsub.txt"): (wb / sub_token / fn).symlink_to(sbox_dir / fn)
(wb / "srs").symlink_to("/opt/srs")
svc_txt = (repo / "systemd" / "sbox-sub.service").read_text("utf-8").replace("__SUB_PORT__", str(sub_port))
pathlib.Path("/etc/systemd/system/sbox-sub.service").write_text(svc_txt, "utf-8")
PY_DEPLOY

echo "[4/7] 安装管理脚本 sb、订阅服务、SRS 更新脚本与服务..."
install -m 755 "${REPO_DIR}/scripts/sb" /usr/bin/sb
install -m 700 "${REPO_DIR}/scripts/sb" /etc/s-box/sb.custom.bak
install -m 755 "${REPO_DIR}/scripts/sub-server.py" /usr/local/sbin/sub-server.py
install -m 755 "${REPO_DIR}/scripts/update-srs.py" /usr/local/sbin/update-srs.py
install -m 755 "${REPO_DIR}/scripts/pick_sni.py" /usr/local/sbin/pick_sni.py
install -m 644 "${REPO_DIR}/config/srs-sources.json" /etc/srs-sources.json
install -m 644 "${REPO_DIR}/config/meta.json" /etc/s-box/meta.json
install -m 644 "${REPO_DIR}/systemd/sing-box.service" /etc/systemd/system/sing-box.service

echo "[5/7] 拉取 SRS 规则集并配置每日 04:17 自动更新..."
/usr/bin/python3 /usr/local/sbin/update-srs.py
systemctl enable --now cron >/dev/null 2>&1 || true
(crontab -l 2>/dev/null | grep -vF "/usr/local/sbin/update-srs.py" || true; echo "17 4 * * * /usr/bin/python3 /usr/local/sbin/update-srs.py >/var/log/update-srs.log 2>&1") | crontab -

echo "[6/7] 配置 BBR+fq、16MB UDP 缓冲与 Hysteria2 端口跳跃..."
bash "${REPO_DIR}/scripts/bbr.sh"
IFACE="$(ip -4 route show default | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
[[ -n "${IFACE}" ]] || { echo "未检测到默认出口网卡" >&2; exit 1; }
iptables -t nat -C PREROUTING -i "${IFACE}" -p udp --dport "${HOP_RANGE}" -j REDIRECT --to-ports "${HY2_PORT}" 2>/dev/null || iptables -t nat -A PREROUTING -i "${IFACE}" -p udp --dport "${HOP_RANGE}" -j REDIRECT --to-ports "${HY2_PORT}"
netfilter-persistent save >/dev/null 2>&1 || true

echo "[7/7] 启动服务..."
systemctl daemon-reload
systemctl enable --now sing-box.service sbox-sub.service
sleep 1
systemctl is-active sing-box.service sbox-sub.service
SUB_TOKEN="$(tr -d '[:space:]' </etc/s-box/subtoken.log)"
echo -e "\n=========================================================="
echo "部署完成！管理菜单请输入: sb"
echo "  SFA (sbox.json)   : http://${VPS_IP}:${SUB_PORT}/${SUB_TOKEN}/sbox.json"
echo "  Clash (clmi.yaml) : http://${VPS_IP}:${SUB_PORT}/${SUB_TOKEN}/clmi.yaml"
echo "  聚合 (jhsub.txt)  : http://${VPS_IP}:${SUB_PORT}/${SUB_TOKEN}/jhsub.txt"
echo "  SRS 本地检测      : $(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${SUB_PORT}/srs/geosite-cn.srs" || true)"
python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); p=m["ports"]; print("放行 TCP:", p["vless"], p["vmess"], p["anytls"], sys.argv[2]); print("放行 UDP:", p["hysteria2"], m["hy2_hop_range"], p["tuic"])' "${REPO_DIR}/config/meta.json" "${SUB_PORT}"
echo "=========================================================="
