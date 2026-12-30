#!/usr/bin/env bash
#
# SB - self-contained sing-box deployment manager for Ubuntu 24.04 LTS.
#
# This program contains credentials by reading /etc/sb/state.json. It never
# enables shell tracing and never places credential values in process titles.

set -Eeuo pipefail
umask 077

readonly SB_VERSION="1.2.5"
readonly SB_SCRIPT_UPDATE_URL_DEFAULT="https://raw.githubusercontent.com/Chaobin8/my-singbox-setup/main/sb.sh"
readonly SB_SCRIPT_UPDATE_FALLBACK_DEFAULT="https://testingcf.jsdelivr.net/gh/Chaobin8/my-singbox-setup@main/sb.sh"
readonly SING_BOX_VERSION="1.14.11"
readonly SING_BOX_AMD64_SHA256="4ee312005becc6cdb9315508f42238d2908eac62cde895d2000aa278ec7feeec"
readonly SING_BOX_ARM64_SHA256="ec4d676f4f92b6f75065eb9b8e5ea9a3f4181d0624ba1517b5bebd4409bf4182"
readonly SELF_PATH="/usr/local/bin/sb"
readonly SING_BOX_BIN="/usr/local/bin/sing-box"
readonly STATE_DIR="/etc/sb"
readonly STATE_FILE="/etc/sb/state.json"
readonly APPLIED_STATE="/var/lib/sb/applied-state.json"
readonly SERVER_CONFIG_DIR="/etc/sing-box"
readonly SERVER_CONFIG="/etc/sing-box/config.json"
readonly HY2_CERT="/etc/sing-box/hy2.crt"
readonly HY2_KEY="/etc/sing-box/hy2.key"
readonly SB_LIB_DIR="/var/lib/sb"
readonly SUB_ROOT="/var/lib/sb/sub"
readonly RULES_DIR="/var/lib/sb/rules"
readonly RULE_SOURCE_VERSION="metacubex-cn-v1"
readonly RULE_SOURCE_MARKER="/var/lib/sb/rules-source"
readonly RULES_SERVICE="/etc/systemd/system/sb-rules.service"
readonly RULES_TIMER="/etc/systemd/system/sb-rules.timer"
readonly CADDYFILE="/etc/caddy/Caddyfile"
readonly SNAPSHOT_ROOT="/var/backups/sb"
readonly ORIGINAL_BACKUP="/var/backups/sb/original-config"
readonly SING_BOX_SERVICE="/etc/systemd/system/sing-box.service"
readonly TARGET_CANDIDATES=(www.microsoft.com www.apple.com www.amazon.com www.cloudflare.com dl.google.com www.bing.com)
RULE_SET_TAGS=(
    geosite-cn
    geoip-cn
)
readonly RULE_SET_TAGS

SB_TMP_ROOT="$(mktemp -d /tmp/sb.XXXXXXXX)"
chmod 700 "$SB_TMP_ROOT"
SB_LOCK_FILE="/run/lock/sb.lock"

cleanup() {
    local root="${SB_TMP_ROOT:-}"
    case "$root" in
        /tmp/sb.*)
            [[ -n "$root" && -d "$root" && ! -L "$root" ]] &&
                rm -rf -- "$root"
            ;;
    esac
}
trap cleanup EXIT

say() { printf '%s\n' "$*"; }
ok() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

# Serialize mutating operations. A child spawned by `sb sync` inherits the
# marker and must not try to acquire the same lock again.
with_lock() {
    if [[ "${SB_LOCK_HELD:-0}" == "1" ]]; then
        "$@"
        return
    fi
    (
        command -v flock >/dev/null 2>&1 ||
            { printf '[ERROR] 缺少 flock 命令。\n' >&2; exit 1; }
        exec 9>"$SB_LOCK_FILE" ||
            { printf '[ERROR] 无法打开锁文件 %s。\n' "$SB_LOCK_FILE" >&2; exit 1; }
        flock -w 60 9 ||
            { printf '[ERROR] 另一个 SB 操作仍在运行，等待锁超时。\n' >&2; exit 1; }
        export SB_LOCK_HELD=1
        "$@"
    )
}

run_sb_action() {
    [[ -x "$SELF_PATH" ]] || { warn "未找到可执行文件：$SELF_PATH"; return 1; }
    local rc=0
    "$SELF_PATH" "$@" || rc=$?
    if (( rc != 0 )); then
        warn "操作失败（退出码 ${rc}）；请查看日志或运行 sb doctor。"
    fi
    return "$rc"
}

make_tmp() {
    local dir
    dir="$(mktemp -d "$SB_TMP_ROOT/work.XXXXXXXX")" ||
        die "无法创建临时目录。"
    chmod 700 "$dir"
    printf '%s\n' "$dir"
}

canonical_path() {
    realpath -e -- "$1"
}

require_root() {
    [[ "${EUID:-$(id -u)}" -eq 0 ]] || die "此操作必须以 root 运行；请使用 sudo。"
}

require_systemd() {
    [[ -d /run/systemd/system ]] || die "未检测到运行中的 systemd；本工具不支持容器或非 systemd 系统。"
}

require_ubuntu_2404() {
    [[ -r /etc/os-release ]] || die "无法读取 /etc/os-release。"
    # shellcheck disable=SC1091
    . /etc/os-release
    [[ "${ID:-}" == "ubuntu" && "${VERSION_ID:-}" == "24.04" ]] ||
        die "仅支持 Ubuntu 24.04 LTS（当前为 ${PRETTY_NAME:-未知系统}）。"
}

host_arch() {
    case "$(uname -m)" in
        x86_64|amd64) printf 'amd64\n' ;;
        aarch64|arm64) printf 'arm64\n' ;;
        *) die "仅支持 amd64 和 arm64。" ;;
    esac
}

require_runtime() {
    require_root
    require_systemd
    require_ubuntu_2404
}

require_state() {
    [[ -f "$STATE_FILE" && ! -L "$STATE_FILE" ]] || die "尚未安装或状态文件缺失；请运行 sudo bash sb.sh install。"
    validate_state_file "$STATE_FILE"
    require_private_file "$STATE_FILE" 600
}

require_applied() {
    [[ -f "$APPLIED_STATE" && ! -L "$APPLIED_STATE" ]] ||
        die "尚无成功发布的版本；请重新运行 sudo bash sb.sh install 恢复。"
    validate_state_file "$APPLIED_STATE"
    require_private_file "$APPLIED_STATE" 600
}

require_private_file() {
    local file mode owner group
    file="$1"
    mode="$2"
    owner="$(stat -c '%u' -- "$file")"
    group="$(stat -c '%g' -- "$file")"
    [[ "$owner" == "0" && "$group" == "0" ]] || die "敏感文件所有者不是 root:root：$file"
    [[ "$(stat -c '%a' -- "$file")" == "$mode" ]] || die "敏感文件权限不是 $mode：$file"
}

validate_hostname() {
    local value="$1"
    [[ ${#value} -ge 1 && ${#value} -le 253 ]] || return 1
    [[ "$value" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || return 1
    [[ "$value" != *..* ]] || return 1
    local label
    local IFS=.
    read -r -a labels <<< "$value"
    for label in "${labels[@]}"; do
        [[ ${#label} -ge 1 && ${#label} -le 63 ]] || return 1
        [[ "$label" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] || return 1
    done
    return 0
}

validate_global_ipv4() {
    local value="$1"
    python3 - "$value" <<'PY'
import ipaddress
import sys

try:
    address = ipaddress.IPv4Address(sys.argv[1])
except ValueError:
    raise SystemExit(1)
if not address.is_global:
    raise SystemExit(1)
PY
}

validate_port() {
    local value="$1"
    [[ "$value" =~ ^[0-9]{1,5}$ ]] || return 1
    (( 10#$value >= 1 && 10#$value <= 65535 ))
}

validate_simple_token() {
    local value="$1"
    [[ ${#value} -ge 16 && ${#value} -le 128 && "$value" =~ ^[A-Za-z0-9_-]+$ ]]
}

validate_fingerprint() {
    case "${1,,}" in
        chrome|firefox|edge|safari|360|qq|ios|android|random|randomized|randomizednoalpn)
            return 0
            ;;
        *) return 1 ;;
    esac
}

validate_state_file() {
    local file="$1"
    [[ -f "$file" && ! -L "$file" ]] || die "状态文件不存在或不是普通文件。"
    if ! python3 - "$file" <<'PY'
import datetime
import ipaddress
import json
import re
import sys
import uuid

path = sys.argv[1]
try:
    with open(path, "r", encoding="utf-8") as handle:
        state = json.load(handle)
except Exception:
    raise SystemExit("state.json 不是有效的 JSON")

def fail(message):
    raise SystemExit("state.json 校验失败：" + message)

def integer(value, label, low=1, high=65535):
    if isinstance(value, bool) or not isinstance(value, int) or not low <= value <= high:
        fail(label)
    return value

def port(value, label):
    return integer(value, label)

def hostname(value, label):
    if not isinstance(value, str) or len(value) > 253:
        fail(label)
    labels = value.split(".")
    if any(not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", part) for part in labels):
        fail(label)

if not isinstance(state, dict) or state.get("schema") != 1:
    fail("schema 必须为 1")
try:
    datetime.datetime.fromisoformat(state["created_at"].replace("Z", "+00:00"))
except Exception:
    fail("created_at 不是 ISO8601")
try:
    public_ip = ipaddress.IPv4Address(state.get("public_ip", ""))
except Exception:
    fail("public_ip 不是 IPv4")
if not public_ip.is_global:
    fail("public_ip 必须是公网 IPv4")
if state.get("default_mode") not in ("Rule", "Global", "Direct"):
    fail("default_mode 必须为 Rule、Global 或 Direct")

reality = state.get("reality")
hy2 = state.get("hysteria2")
sub = state.get("subscription")
if not isinstance(reality, dict) or not isinstance(hy2, dict) or not isinstance(sub, dict):
    fail("缺少 reality、hysteria2 或 subscription")

reality_port = port(reality.get("listen_port"), "reality.listen_port")
hy2_port = port(hy2.get("listen_port"), "hysteria2.listen_port")
sub_port = port(sub.get("port"), "subscription.port")
if len({reality_port, hy2_port, sub_port}) != 3:
    fail("三个监听端口必须互不相同")
hostname(reality.get("target"), "reality.target")
fingerprint = reality.get("fingerprint")
if fingerprint not in ("chrome", "firefox", "edge", "safari", "360", "qq", "ios", "android", "random", "randomized", "randomizednoalpn"):
    fail("reality.fingerprint")
try:
    uuid.UUID(reality.get("uuid", ""))
except Exception:
    fail("reality.uuid")
if not isinstance(reality.get("short_id"), str) or not re.fullmatch(r"[0-9a-fA-F]{2,16}", reality["short_id"]) or len(reality["short_id"]) % 2:
    fail("reality.short_id")
for field in ("private_key", "public_key"):
    if not isinstance(reality.get(field), str) or not re.fullmatch(r"[A-Za-z0-9_-]{32,128}", reality[field]):
        fail("reality." + field)

hostname(hy2.get("sni"), "hysteria2.sni")
password = hy2.get("password")
if not isinstance(password, str) or not 16 <= len(password) <= 256 or any(ch in password for ch in "\r\n\0"):
    fail("hysteria2.password")
if hy2.get("cert_path") != "/etc/sing-box/hy2.crt" or hy2.get("key_path") != "/etc/sing-box/hy2.key":
    fail("Hysteria2 证书路径不符合固定约定")
if not isinstance(hy2.get("cert_public_key_sha256"), str) or not re.fullmatch(r"[A-Za-z0-9+/]{43}=", hy2["cert_public_key_sha256"]):
    fail("hysteria2.cert_public_key_sha256")
if not isinstance(hy2.get("cert_sha256"), str) or not re.fullmatch(r"[0-9a-f]{64}", hy2["cert_sha256"]):
    fail("hysteria2.cert_sha256")
if not isinstance(hy2.get("cert_pending"), bool):
    fail("hysteria2.cert_pending")
if not isinstance(sub.get("token"), str) or not re.fullmatch(r"[A-Za-z0-9_-]{16,128}", sub["token"]):
    fail("subscription.token")
PY
    then
        die "状态文件校验失败；未输出任何凭据。请从备份恢复或修正文件权限后重试。"
    fi
}

select_public_ip() {
    local candidate token metadata
    if [[ -n "${SB_PUBLIC_IP:-}" ]]; then
        candidate="$SB_PUBLIC_IP"
        validate_global_ipv4 "$candidate" || die "SB_PUBLIC_IP 必须是公网 IPv4 地址。"
        printf '%s\n' "$candidate"
        return 0
    fi

    token="$(curl -4 -fsS --connect-timeout 2 --max-time 3 -X PUT \
        -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' \
        --noproxy '*' http://169.254.169.254/latest/api/token 2>/dev/null || true)"
    if [[ -n "$token" ]]; then
        metadata="$(curl -4 -fsS --connect-timeout 2 --max-time 3 \
            -H "X-aws-ec2-metadata-token: $token" \
            --noproxy '*' http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || true)"
        unset token
        if validate_global_ipv4 "$metadata"; then
            printf '%s\n' "$metadata"
            return 0
        fi
    fi

    local endpoint
    for endpoint in https://api.ipify.org https://checkip.amazonaws.com https://icanhazip.com; do
        candidate="$(curl -4 -fsS --connect-timeout 4 --max-time 8 "$endpoint" 2>/dev/null || true)"
        candidate="${candidate//$'\r'/}"
        candidate="${candidate//$'\n'/}"
        if validate_global_ipv4 "$candidate"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    die "无法取得公网 IPv4；已中止，未生成使用错误地址的订阅。可设置 SB_PUBLIC_IP 后重试。"
}

tls_probe_output_supported() {
    local output="$1"
    grep -Eq '^(New, TLSv1\.3, Cipher is |Protocol version: TLSv1\.3$|Protocol *: TLSv1\.3$)' <<< "$output" &&
        grep -Eq '^ALPN protocol: h2$' <<< "$output" &&
        grep -Eq 'Verify return code: 0 \(ok\)' <<< "$output"
}

target_supports_reality() {
    local host="$1" output
    validate_hostname "$host" || return 1
    output="$({ timeout 9 openssl s_client -4 -connect "${host}:443" -servername "$host" \
        -tls1_3 -alpn h2 -verify_hostname "$host" -verify_return_error \
        </dev/null 2>&1 || true; } | tr -d '\r\000')"
    tls_probe_output_supported "$output"
}

fingerprint_advisory() {
    local fp="${1,,}"
    case "$fp" in
        chrome)
            printf '提示：sing-box %s 的 chrome 仍映射 Chrome 133 uTLS（含 ML-KEM 两段握手，与 Xray Chrome 155 不同）；若遇间歇断流，可单变量切换 firefox/safari/ios 测试。\n' "$SING_BOX_VERSION"
            ;;
        firefox|safari)
            printf '提示：%s 指纹在 sing-box 与 Xray 间一致，适合做单变量对比测试。\n' "$fp"
            ;;
        ios|edge|qq)
            printf '提示：%s 为单包小指纹，兼容本 sing-box 服务端（可避开 ML-KEM 分包），但请勿照搬到 Xray 26.9.8+ 服务端。\n' "$fp"
            ;;
        random|randomized|randomizednoalpn)
            printf '注意：%s 为随机指纹，不利于稳定排查与单变量对比；建议优先使用 chrome、firefox 或 safari。\n' "$fp"
            ;;
        *)
            return 0
            ;;
    esac
}

probe_reality_targets() {
    local attempts="${SB_TARGET_PROBES:-3}"
    local timeout_s="${SB_TARGET_TIMEOUT:-4}"
    python3 - "$attempts" "$timeout_s" "$@" <<'PY'
import json
import socket
import ssl
import statistics
import sys
import time

attempts = max(1, min(10, int(sys.argv[1])))
timeout_s = max(1.0, min(15.0, float(sys.argv[2])))
hosts = sys.argv[3:]

ctx = ssl.create_default_context()
ctx.minimum_version = ssl.TLSVersion.TLSv1_3
ctx.set_alpn_protocols(["h2"])

results = []
for host in hosts:
    rtts = []
    errors = []
    for idx in range(attempts):
        sock = None
        ssock = None
        start = time.monotonic()
        try:
            infos = socket.getaddrinfo(host, 443, socket.AF_INET, socket.SOCK_STREAM)
            if not infos:
                raise OSError("no IPv4 A record")
            sockaddr = infos[0][4]
            sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            sock.settimeout(timeout_s)
            sock.connect(sockaddr)
            ssock = ctx.wrap_socket(sock, server_hostname=host)
            sock = None
            proto = ssock.version()
            alpn = ssock.selected_alpn_protocol()
            if proto != "TLSv1.3":
                raise ssl.SSLError(f"protocol={proto}")
            if alpn != "h2":
                raise ssl.SSLError(f"alpn={alpn}")
            rtts.append(round((time.monotonic() - start) * 1000.0, 1))
        except Exception as exc:
            msg = str(exc).strip() or exc.__class__.__name__
            if len(msg) > 80:
                msg = msg[:77] + "..."
            errors.append(msg)
        finally:
            if ssock is not None:
                try:
                    ssock.close()
                except Exception:
                    pass
            if sock is not None:
                try:
                    sock.close()
                except Exception:
                    pass
        if idx + 1 < attempts:
            time.sleep(0.1)
    median_ms = round(statistics.median(rtts), 1) if rtts else None
    min_ms = min(rtts) if rtts else None
    max_ms = max(rtts) if rtts else None
    results.append({
        "host": host,
        "ok": len(rtts),
        "total": attempts,
        "median_ms": median_ms,
        "min_ms": min_ms,
        "max_ms": max_ms,
        "error": errors[0] if errors else "",
    })

results.sort(key=lambda r: (-r["ok"], r["median_ms"] if r["median_ms"] is not None else 1e9, r["host"]))
print(json.dumps(results, ensure_ascii=False))
PY
}

choose_reality_target() {
    local requested="${SB_TARGET:-}" host
    if [[ -n "$requested" ]]; then
        validate_hostname "$requested" || die "SB_TARGET 不是合法主机名。"
        if [[ "${SB_FORCE:-0}" != "1" ]] && ! target_supports_reality "$requested"; then
            die "指定的 SB_TARGET 不支持 TLS 1.3 + ALPN h2；未修改状态。"
        fi
        printf '%s\n' "$requested"
        return 0
    fi
    for host in "${TARGET_CANDIDATES[@]}"; do
        if target_supports_reality "$host"; then
            printf '%s\n' "$host"
            return 0
        fi
    done
    die "所有候选目标站均不支持 TLS 1.3 + ALPN h2；未初始化状态。"
}

generate_hy2_certificate() {
    local sni="$1" key_out="$2" cert_out="$3" metadata_out="$4"
    if ! python3 - "$SING_BOX_BIN" "$sni" "$key_out" "$cert_out" "$metadata_out" <<'PY'; then
import base64
import hashlib
import re
import subprocess
import sys

sing_box, sni, key_path, cert_path, metadata_path = sys.argv[1:]
try:
    generated = subprocess.run(
        [sing_box, "generate", "tls-keypair", sni, "--months", "120"],
        check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout
    key_match = re.search(r"-----BEGIN PRIVATE KEY-----.*?-----END PRIVATE KEY-----\s*", generated, re.S)
    cert_match = re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----\s*", generated, re.S)
    if not key_match or not cert_match:
        raise ValueError("unexpected keypair output")
    key = key_match.group(0)
    cert = cert_match.group(0)
    text = subprocess.run(
        ["openssl", "pkey", "-text", "-noout"],
        input=key, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout
    if "ED25519" in text.upper() or not ("prime256v1" in text or "modulus:" in text.lower()):
        raise ValueError("unsupported key type")
    public_der = subprocess.run(
        ["openssl", "x509", "-pubkey", "-noout"],
        input=cert, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout
    public_der = subprocess.run(
        ["openssl", "pkey", "-pubin", "-outform", "DER"],
        input=public_der.encode(), check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout
    certificate_der = subprocess.run(
        ["openssl", "x509", "-outform", "DER"],
        input=cert.encode(), check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout
    public_pin = base64.b64encode(hashlib.sha256(public_der).digest()).decode("ascii")
    certificate_sha256 = hashlib.sha256(certificate_der).hexdigest()
    with open(key_path, "w", encoding="ascii", newline="\n") as handle:
        handle.write(key)
    with open(cert_path, "w", encoding="ascii", newline="\n") as handle:
        handle.write(cert)
    import json
    with open(metadata_path, "w", encoding="utf-8") as handle:
        json.dump({
            "cert_public_key_sha256": public_pin,
            "cert_sha256": certificate_sha256,
        }, handle, separators=(",", ":"))
except Exception as exc:
    print("[ERROR] 生成 Hysteria2 证书或计算固定值失败；未输出密钥内容。", file=sys.stderr)
    raise SystemExit(1) from exc
PY
        die "生成 Hysteria2 证书失败；未输出密钥内容。"
    fi
    chmod 600 "$key_out" "$cert_out" "$metadata_out"
}

create_initial_state() {
    local state_out="$1" public_ip="$2" target="$3" sni="$4"
    if ! python3 - "$SING_BOX_BIN" "$state_out" "$public_ip" "$target" "$sni" <<'PY'; then
import base64
import datetime
import hashlib
import json
import os
import re
import secrets
import subprocess
import sys
import uuid

sing_box, state_path, public_ip, target, sni = sys.argv[1:]
try:
    generated_uuid = subprocess.run(
        [sing_box, "generate", "uuid"], check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout.strip()
    uuid.UUID(generated_uuid)
    reality_output = subprocess.run(
        [sing_box, "generate", "reality-keypair"], check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout
    key_fields = dict(re.findall(r"^(PrivateKey|PublicKey):[ \t]*(.*)$", reality_output, re.M))
    if set(key_fields) != {"PrivateKey", "PublicKey"}:
        raise ValueError("unexpected reality keypair output")
    generated = subprocess.run(
        [sing_box, "generate", "tls-keypair", sni, "--months", "120"], check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout
    key = re.search(r"-----BEGIN PRIVATE KEY-----.*?-----END PRIVATE KEY-----\s*", generated, re.S)
    cert = re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----\s*", generated, re.S)
    if not key or not cert:
        raise ValueError("unexpected certificate output")
    key_text = key.group(0)
    cert_text = cert.group(0)
    algorithm = subprocess.run(
        ["openssl", "pkey", "-text", "-noout"], input=key_text, check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout
    if "ED25519" in algorithm.upper() or not ("prime256v1" in algorithm or "modulus:" in algorithm.lower()):
        raise ValueError("unsupported certificate key type")
    public_key = subprocess.run(
        ["openssl", "x509", "-pubkey", "-noout"], input=cert_text, check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ).stdout
    public_der = subprocess.run(
        ["openssl", "pkey", "-pubin", "-outform", "DER"], input=public_key.encode(), check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout
    cert_der = subprocess.run(
        ["openssl", "x509", "-outform", "DER"], input=cert_text.encode(), check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout
    state = {
        "schema": 1,
        "created_at": datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"),
        "public_ip": public_ip,
        "default_mode": "Rule",
        "reality": {
            "listen_port": 443,
            "target": target,
            "uuid": generated_uuid,
            "short_id": secrets.token_hex(8),
            "private_key": key_fields["PrivateKey"].strip(),
            "public_key": key_fields["PublicKey"].strip(),
            "fingerprint": "firefox",
        },
        "hysteria2": {
            "listen_port": 8443,
            "password": secrets.token_urlsafe(32),
            "sni": sni,
            "cert_path": "/etc/sing-box/hy2.crt",
            "key_path": "/etc/sing-box/hy2.key",
            "cert_public_key_sha256": base64.b64encode(hashlib.sha256(public_der).digest()).decode("ascii"),
            "cert_sha256": hashlib.sha256(cert_der).hexdigest(),
            "cert_pending": False,
        },
        "subscription": {
            "port": 18080,
            "token": secrets.token_hex(24),
        },
    }
    os.makedirs("/etc/sing-box", mode=0o700, exist_ok=True)
    for path, content in (("/etc/sing-box/hy2.key", key_text), ("/etc/sing-box/hy2.crt", cert_text)):
        with open(path, "w", encoding="ascii", newline="\n") as handle:
            handle.write(content)
        os.chmod(path, 0o600)
    with open(state_path, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(state, handle, ensure_ascii=False, indent=2)
        handle.write("\n")
    os.chmod(state_path, 0o600)
except Exception as exc:
    print("[ERROR] 初始化密钥或状态失败；未输出任何凭据内容。", file=sys.stderr)
    raise SystemExit(1) from exc
PY
        die "初始化状态失败；未输出任何凭据内容。"
    fi
}

render_state() {
    local state_file="$1" out_dir="$2"
    mkdir -p -- "$out_dir"
    chmod 700 "$out_dir"
    if ! python3 - "$state_file" "$out_dir" <<'PY'; then
import base64
import json
import os
import sys
from urllib.parse import quote, urlencode

import yaml

state_path, out_dir = sys.argv[1:]
with open(state_path, "r", encoding="utf-8") as handle:
    state = json.load(handle)

public_ip = state["public_ip"]
mode = state["default_mode"]
reality = state["reality"]
hy2 = state["hysteria2"]
sub = state["subscription"]


def write_text(name, text):
    path = os.path.join(out_dir, name)
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(text)
    os.chmod(path, 0o600)


def write_json(name, value):
    write_text(name, json.dumps(value, ensure_ascii=False, indent=2) + "\n")


server = {
    "log": {"level": "warn", "timestamp": True},
    "dns": {
        "servers": [{"type": "local", "tag": "local"}],
        "strategy": "ipv4_only",
    },
    "inbounds": [
        {
            "type": "vless",
            "tag": "vless-in",
            "listen": "0.0.0.0",
            "listen_port": reality["listen_port"],
            "users": [
                {
                    "name": "main",
                    "uuid": reality["uuid"],
                    "flow": "xtls-rprx-vision",
                }
            ],
            "tls": {
                "enabled": True,
                "server_name": reality["target"],
                "reality": {
                    "enabled": True,
                    "handshake": {"server": reality["target"], "server_port": 443},
                    "private_key": reality["private_key"],
                    "short_id": [reality["short_id"]],
                },
            },
        },
        {
            "type": "hysteria2",
            "tag": "hy2-in",
            "listen": "0.0.0.0",
            "listen_port": hy2["listen_port"],
            "users": [{"name": "main", "password": hy2["password"]}],
            "tls": {
                "enabled": True,
                "server_name": hy2["sni"],
                "alpn": ["h3"],
                "certificate_path": hy2["cert_path"],
                "key_path": hy2["key_path"],
            },
        },
    ],
    "outbounds": [{"type": "direct", "tag": "direct"}],
    "route": {"rules": [], "final": "direct", "default_domain_resolver": "local"},
}
write_json("config.json", server)

google_domains = [
    "google.com", "googleplay.com", "googleapis.com", "googleapis.cn",
    "google.cn", "google.com.cn", "g.cn",
    "gstatic.com", "gstatic.cn", "googleusercontent.com", "ggpht.com",
    "ggpht.cn", "gvt1.com", "gvt2.com", "gvt3.com", "gvt1-cn.com",
    "gvt2-cn.com", "gvt3-cn.com", "xn--ngstr-lra8j.com",
    "xn--ngstr-cn-8za9o.com", "googlezip.net", "android.com", "1e100.net",
]
telegram_domains = [
    "telegram.org", "t.me", "telegram.me", "telesco.pe", "telegra.ph",
    "tdesktop.com", "telegram.dog", "cdn-telegram.org",
]
# Additional suffixes that are known to be domestic services and should bypass
# both FakeIP and the proxy, unless an earlier explicit proxy rule matches.
# Keep this list small and explicit; add domains here when a domestic service
# is incorrectly routed through the proxy.
extra_cn_direct_domains = [
    "cn",
]
proxy_domains = google_domains + telegram_domains
local_dns_domains = [
    "lan", "local", "localhost", "msftconnecttest.com", "msftncsi.com",
    "ptlogin2.qq.com", "market.xiaomi.com", "ntp.org", "time.apple.com",
    "time.windows.com", "ntp.aliyun.com", "ntp.tencent.com",
]
telegram_ip_cidrs = [
    # Synced with https://core.telegram.org/resources/cidr.txt
    "149.154.160.0/20", "91.105.192.0/23", "91.108.4.0/22",
    "91.108.8.0/22", "91.108.12.0/22", "91.108.16.0/22",
    "91.108.20.0/22", "91.108.56.0/22", "185.76.151.0/24",
    "2001:b28:f23d::/48", "2001:b28:f23f::/48",
    "2001:67c:4e8::/48", "2001:b28:f23c::/48",
    "2a0a:f280::/32",
]

client = {
    "log": {"level": "warn", "timestamp": True},
    "experimental": {
        "cache_file": {"enabled": True, "store_fakeip": True, "store_dns": False},
        "clash_api": {
            "external_controller": "127.0.0.1:9090",
            "external_ui": "ui",
            "default_mode": mode,
        },
    },
    "http_clients": [{"tag": "http-client-direct"}],
    "dns": {
        "servers": [
            {"type": "fakeip", "tag": "fakeip", "inet4_range": "198.18.0.0/15"},
            {"type": "https", "tag": "dns-cn", "server": "223.5.5.5"},
            {"type": "https", "tag": "dns-proxy", "server": "8.8.8.8", "detour": "✈️ Proxy"},
        ],
        "rules": [
            {"clash_mode": "Direct", "action": "route", "server": "dns-cn"},
            {"clash_mode": "Global", "query_type": ["A", "AAAA"], "action": "route", "server": "fakeip"},
            {"clash_mode": "Global", "action": "route", "server": "dns-proxy"},
            {"domain_suffix": proxy_domains, "query_type": ["A", "AAAA"], "action": "route", "server": "fakeip"},
            {"domain_suffix": proxy_domains, "action": "route", "server": "dns-proxy"},
            {"rule_set": ["geosite-cn"], "action": "route", "server": "dns-cn"},
            {"domain_suffix": extra_cn_direct_domains, "action": "route", "server": "dns-cn"},
            {"domain_suffix": local_dns_domains, "action": "route", "server": "dns-cn"},
            {"query_type": ["A", "AAAA"], "action": "route", "server": "fakeip"},
        ],
        "final": "dns-proxy",
        "strategy": "ipv4_only",
        "cache_capacity": 4096,
        "optimistic": {"enabled": True, "timeout": "1h"},
        "timeout": "5s",
        "reverse_mapping": True,
    },
    "inbounds": [
        {
            "type": "tun",
            "tag": "tun-in",
            "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
            "auto_route": True,
            "strict_route": True,
            "mtu": 1360,
            "platform": {
                "http_proxy": {
                    "enabled": True,
                    "server": "127.0.0.1",
                    "server_port": 7890,
                }
            },
        },
        {
            "type": "mixed",
            "tag": "mixed-in",
            "listen": "127.0.0.1",
            "listen_port": 7890,
        },
    ],
    "outbounds": [
        {
            "type": "vless",
            "tag": "reality",
            "server": public_ip,
            "server_port": reality["listen_port"],
            "uuid": reality["uuid"],
            "flow": "xtls-rprx-vision",
            "packet_encoding": "xudp",
            "tls": {
                "enabled": True,
                "server_name": reality["target"],
                "utls": {"enabled": True, "fingerprint": reality["fingerprint"]},
                "reality": {
                    "enabled": True,
                    "public_key": reality["public_key"],
                    "short_id": reality["short_id"],
                },
            },
        },
        {
            "type": "hysteria2",
            "tag": "hysteria2",
            "server": public_ip,
            "server_port": hy2["listen_port"],
            "password": hy2["password"],
            "tls": {
                "enabled": True,
                "server_name": hy2["sni"],
                "alpn": ["h3"],
                "certificate_public_key_sha256": hy2["cert_public_key_sha256"],
            },
        },
        {
            "type": "urltest",
            "tag": "♻️ 自动选择",
            "outbounds": ["reality", "hysteria2"],
            "url": "http://www.gstatic.com/generate_204",
            "interval": "1m0s",
            "tolerance": 50,
            "interrupt_exist_connections": True,
        },
        {
            "type": "selector",
            "tag": "✈️ Proxy",
            "default": "♻️ 自动选择",
            "outbounds": ["♻️ 自动选择", "reality", "hysteria2"],
        },
        {"type": "direct", "tag": "🎯 direct"},
    ],
    "route": {
        "default_http_client": "http-client-direct",
        "rules": [
            {"action": "sniff"},
            {
                "type": "logical",
                "mode": "or",
                "rules": [
                    {"protocol": ["dns"]},
                    {"port": 53},
                ],
                "action": "hijack-dns",
            },
            {"network": ["tcp", "udp"], "port": 853, "action": "reject"},
            {"clash_mode": "Direct", "outbound": "🎯 direct"},
            {"ip_cidr": ["::/0"], "action": "reject"},
            {"ip_is_private": True, "outbound": "🎯 direct"},
            {"ip_cidr": [f"{public_ip}/32"], "outbound": "🎯 direct"},
            {"network": ["udp"], "port": 123, "outbound": "🎯 direct"},
            {"clash_mode": "Global", "network": ["udp"], "port": 443, "action": "reject"},
            {"clash_mode": "Global", "outbound": "✈️ Proxy"},
            {"domain_suffix": google_domains, "network": ["udp"], "port": 443, "action": "reject"},
            {"domain_suffix": google_domains, "outbound": "✈️ Proxy"},
            {"domain_suffix": telegram_domains, "outbound": "✈️ Proxy"},
            {"ip_cidr": telegram_ip_cidrs, "outbound": "✈️ Proxy"},
            {"domain_suffix": extra_cn_direct_domains, "outbound": "🎯 direct"},
            {"rule_set": ["geosite-cn", "geoip-cn"], "outbound": "🎯 direct"},
            {"network": ["udp"], "port": 443, "action": "reject"},
        ],
        "rule_set": [
            {
                "type": "remote",
                "tag": "geosite-cn",
                "url": "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geosite/cn.srs",
                "update_interval": "24h0m0s",
            },
            {
                "type": "remote",
                "tag": "geoip-cn",
                "url": "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip/cn.srs",
                "update_interval": "24h0m0s",
            },
        ],
        "final": "✈️ Proxy",
        "auto_detect_interface": True,
        "default_domain_resolver": "dns-cn",
    },
}
for rule_set_entry in client["route"]["rule_set"]:
    rule_set_entry["url"] = (
        f"http://{public_ip}:{sub['port']}/rules/{rule_set_entry['tag']}.srs"
    )
write_json("sing-box.json", client)

mihomo_rules = [
    "DOMAIN-SUFFIX,local,DIRECT",
    "DOMAIN-SUFFIX,lan,DIRECT",
    "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,100.64.0.0/10,DIRECT,no-resolve",
    "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,169.254.0.0/16,DIRECT,no-resolve",
    "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
    "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
    "IP-CIDR,224.0.0.0/4,DIRECT,no-resolve",
    "IP-CIDR,255.255.255.255/32,DIRECT,no-resolve",
    f"IP-CIDR,{public_ip}/32,DIRECT,no-resolve",
    "AND,((NETWORK,UDP),(DST-PORT,123)),DIRECT",
    "DST-PORT,853,REJECT",
    "AND,((NETWORK,UDP),(DST-PORT,443),(GEOSITE,google)),REJECT",
]
mihomo_rules += [f"DOMAIN-SUFFIX,{domain},Proxy" for domain in google_domains]
mihomo_rules += [f"DOMAIN-SUFFIX,{domain},Proxy" for domain in telegram_domains]
for cidr in telegram_ip_cidrs:
    if ":" in cidr:
        mihomo_rules.append(f"IP-CIDR6,{cidr},Proxy,no-resolve")
    else:
        mihomo_rules.append(f"IP-CIDR,{cidr},Proxy,no-resolve")
mihomo_rules += [f"DOMAIN-SUFFIX,{domain},DIRECT" for domain in extra_cn_direct_domains]
mihomo_rules += [
    "GEOSITE,cn,DIRECT",
    "GEOIP,CN,DIRECT",
    "AND,((NETWORK,UDP),(DST-PORT,443)),REJECT",
    "MATCH,Proxy",
]

mihomo = {
    "mode": "rule",
    "log-level": "info",
    "allow-lan": False,
    "ipv6": False,
    "proxies": [
        {
            "name": "SB-Reality",
            "type": "vless",
            "server": public_ip,
            "port": reality["listen_port"],
            "uuid": reality["uuid"],
            "udp": True,
            "flow": "xtls-rprx-vision",
            "tls": True,
            "servername": reality["target"],
            "client-fingerprint": reality["fingerprint"],
            "reality-opts": {
                "public-key": reality["public_key"],
                "short-id": reality["short_id"],
            },
        },
        {
            "name": "SB-Hysteria2",
            "type": "hysteria2",
            "server": public_ip,
            "port": hy2["listen_port"],
            "password": hy2["password"],
            "sni": hy2["sni"],
            "alpn": ["h3"],
            "fingerprint": hy2["cert_sha256"],
            "skip-cert-verify": False,
        },
    ],
    "dns": {
        "enable": True,
        "listen": "0.0.0.0:1053",
        "ipv6": False,
        "enhanced-mode": "fake-ip",
        "fake-ip-range": "198.18.0.1/16",
        "fake-ip-filter-mode": "rule",
        "fake-ip-filter": [
            "GEOSITE,google,fake-ip",
            "GEOSITE,telegram,fake-ip",
            "DOMAIN-SUFFIX,google.cn,fake-ip",
            "DOMAIN-SUFFIX,google.com.cn,fake-ip",
            "DOMAIN-SUFFIX,g.cn,fake-ip",
            "DOMAIN-SUFFIX,googleapis.cn,fake-ip",
            "DOMAIN-SUFFIX,gstatic.cn,fake-ip",
            "DOMAIN-SUFFIX,ggpht.cn,fake-ip",
            "GEOSITE,cn,real-ip",
            *[f"DOMAIN-SUFFIX,{domain},real-ip" for domain in extra_cn_direct_domains],
            "DOMAIN-SUFFIX,lan,real-ip",
            "DOMAIN-SUFFIX,local,real-ip",
            "DOMAIN,localhost,real-ip",
            "DOMAIN,localhost.ptlogin2.qq.com,real-ip",
            "DOMAIN,market.xiaomi.com,real-ip",
            "DOMAIN-SUFFIX,msftconnecttest.com,real-ip",
            "DOMAIN-SUFFIX,msftncsi.com,real-ip",
            "DOMAIN-SUFFIX,ntp.org,real-ip",
            "DOMAIN,time.apple.com,real-ip",
            "DOMAIN,time.windows.com,real-ip",
            "DOMAIN,ntp.aliyun.com,real-ip",
            "DOMAIN,ntp.tencent.com,real-ip",
            "MATCH,fake-ip",
        ],
        "default-nameserver": ["223.5.5.5", "119.29.29.29"],
        "nameserver": [
            "https://8.8.8.8/dns-query#Proxy",
            "https://1.1.1.1/dns-query#Proxy",
        ],
        "nameserver-policy": {
            "+.google.cn": ["https://8.8.8.8/dns-query#Proxy", "https://1.1.1.1/dns-query#Proxy"],
            "+.google.com.cn": ["https://8.8.8.8/dns-query#Proxy", "https://1.1.1.1/dns-query#Proxy"],
            "+.g.cn": ["https://8.8.8.8/dns-query#Proxy", "https://1.1.1.1/dns-query#Proxy"],
            "+.googleapis.cn": ["https://8.8.8.8/dns-query#Proxy", "https://1.1.1.1/dns-query#Proxy"],
            "+.gstatic.cn": ["https://8.8.8.8/dns-query#Proxy", "https://1.1.1.1/dns-query#Proxy"],
            "+.ggpht.cn": ["https://8.8.8.8/dns-query#Proxy", "https://1.1.1.1/dns-query#Proxy"],
            "geosite:cn": ["223.5.5.5", "119.29.29.29"],
            "+.cn": ["223.5.5.5", "119.29.29.29"],
            "+.lan": ["223.5.5.5", "119.29.29.29"],
            "+.local": ["223.5.5.5", "119.29.29.29"],
            "localhost": ["223.5.5.5", "119.29.29.29"],
            "localhost.ptlogin2.qq.com": ["223.5.5.5", "119.29.29.29"],
            "market.xiaomi.com": ["223.5.5.5", "119.29.29.29"],
            "+.msftconnecttest.com": ["223.5.5.5", "119.29.29.29"],
            "+.msftncsi.com": ["223.5.5.5", "119.29.29.29"],
            "+.ntp.org": ["223.5.5.5", "119.29.29.29"],
            "time.apple.com": ["223.5.5.5", "119.29.29.29"],
            "time.windows.com": ["223.5.5.5", "119.29.29.29"],
            "ntp.aliyun.com": ["223.5.5.5", "119.29.29.29"],
            "ntp.tencent.com": ["223.5.5.5", "119.29.29.29"],
        },
        "proxy-server-nameserver": ["223.5.5.5", "119.29.29.29"],
        "direct-nameserver": ["223.5.5.5", "119.29.29.29"],
    },
    "proxy-groups": [
        {
            "name": "Proxy",
            "type": "select",
            "proxies": ["Auto", "SB-Reality", "SB-Hysteria2"],
        },
        {
            "name": "Auto",
            "type": "url-test",
            "url": "http://www.gstatic.com/generate_204",
            "interval": 60,
            "tolerance": 50,
            "proxies": ["SB-Reality", "SB-Hysteria2"],
        },
    ],
    "rules": mihomo_rules,
}
write_text(
    "mihomo.yaml",
    yaml.safe_dump(mihomo, allow_unicode=True, sort_keys=False, default_flow_style=False, width=4096),
)

query_items = [
    ("encryption", "none"),
    ("security", "reality"),
    ("sni", reality["target"]),
    ("fp", reality["fingerprint"]),
    ("pbk", reality["public_key"]),
    ("sid", reality["short_id"]),
    ("type", "tcp"),
    ("flow", "xtls-rprx-vision"),
]
query = "&".join(quote(key, safe="") + "=" + quote(value, safe="") for key, value in query_items)
fragment = quote("SB-Reality", safe="")
uri = f"vless://{reality['uuid']}@{public_ip}:{reality['listen_port']}?{query}#{fragment}\n"
write_text("shadowrocket.txt", base64.b64encode(uri.encode("utf-8")).decode("ascii") + "\n")

caddyfile = f"""{{
\tadmin off
\tlog default {{
\t\toutput discard
\t}}
}}

http://:{sub['port']} {{
	bind 0.0.0.0
	header {{
		Cache-Control "no-store"
		X-Content-Type-Options "nosniff"
		Referrer-Policy "no-referrer"
		X-Robots-Tag "noindex, nofollow"
		-Server
	}}
	handle_path /rules/* {{
		root * /var/lib/sb/rules
		file_server
	}}
	handle {{
		root * /var/lib/sb/sub
		file_server {{
			hide .*
		}}
	}}
}}
"""
if sub["token"] in caddyfile:
    raise RuntimeError("Caddyfile must not contain the subscription token")
write_text("Caddyfile", caddyfile)
PY
        die "配置渲染失败；未输出任何凭据。"
    fi
}

validate_render_dir() {
    local out_dir="$1" state_file="$2" sb_bin tmp_caddy server_for_check
    sb_bin="${SING_BOX_BIN}"
    if [[ -n "${SB_SING_BOX_BIN:-}" ]]; then
        sb_bin="$SB_SING_BOX_BIN"
    fi
    [[ -x "$sb_bin" ]] || die "找不到可执行的 sing-box，无法校验渲染结果。"
    for tmp_caddy in config.json sing-box.json mihomo.yaml shadowrocket.txt Caddyfile; do
        [[ -f "$out_dir/$tmp_caddy" && ! -L "$out_dir/$tmp_caddy" ]] ||
            die "渲染结果缺少文件：$tmp_caddy"
    done
    if ! python3 - "$out_dir" "$state_file" <<'PY'; then
import base64
import json
import os
import sys
from urllib.parse import parse_qs, urlsplit

import yaml

out_dir, state_path = sys.argv[1:]
with open(state_path, "r", encoding="utf-8") as handle:
    state = json.load(handle)
server = json.load(open(os.path.join(out_dir, "config.json"), encoding="utf-8"))
client = json.load(open(os.path.join(out_dir, "sing-box.json"), encoding="utf-8"))
mihomo = yaml.safe_load(open(os.path.join(out_dir, "mihomo.yaml"), encoding="utf-8"))

assert all(item.get("type") != "tun" for item in server.get("inbounds", []))
assert all(item.get("listen") == "0.0.0.0" for item in server.get("inbounds", []))
assert all("multiplex" not in item for item in server.get("inbounds", []))
assert all("masquerade" not in item for item in server.get("inbounds", []) if item.get("type") == "hysteria2")
assert "experimental" not in server and "clash_api" not in json.dumps(server)
assert server["route"]["default_domain_resolver"] == "local"
assert server["dns"]["strategy"] == "ipv4_only"

inbound_types = [item["type"] for item in client["inbounds"]]
assert inbound_types == ["tun", "mixed"]
tun = client["inbounds"][0]
assert tun["address"] == ["172.19.0.1/30", "fdfe:dcba:9876::1/126"] and tun["auto_route"] is True and tun["strict_route"] is True
assert tun["mtu"] == 1360
assert "platform" in tun and tun["platform"]["http_proxy"]["enabled"] is True
assert [item["tag"] for item in client["outbounds"]] == [
    "reality", "hysteria2", "♻️ 自动选择", "✈️ Proxy", "🎯 direct",
]
for item in client["outbounds"]:
    if item.get("type") == "vless":
        assert item.get("flow") == "xtls-rprx-vision"
        assert "multiplex" not in item
assert client["outbounds"][2]["type"] == "urltest"
assert client["outbounds"][2]["outbounds"] == ["reality", "hysteria2"]
assert client["outbounds"][2]["interval"] == "1m0s"
assert client["outbounds"][2]["tolerance"] == 50
assert client["outbounds"][2]["interrupt_exist_connections"] is True
assert client["outbounds"][3]["type"] == "selector"
assert client["outbounds"][3]["default"] == "♻️ 自动选择"
assert client["outbounds"][3]["outbounds"] == ["♻️ 自动选择", "reality", "hysteria2"]
assert client["route"]["final"] == "✈️ Proxy"
assert any(
    rule.get("ip_cidr") == ["::/0"] and rule.get("action") == "reject"
    for rule in client["route"]["rules"]
)
assert next(
    index for index, rule in enumerate(client["route"]["rules"])
    if rule.get("clash_mode") == "Direct"
) < next(
    index for index, rule in enumerate(client["route"]["rules"])
    if rule.get("ip_cidr") == ["::/0"]
) < next(
    index for index, rule in enumerate(client["route"]["rules"])
    if rule.get("clash_mode") == "Global" and rule.get("outbound") == "✈️ Proxy"
)
assert client["experimental"]["cache_file"] == {"enabled": True, "store_fakeip": True, "store_dns": False}
assert client["experimental"]["clash_api"]["external_controller"] == "127.0.0.1:9090"
assert client["experimental"]["clash_api"]["default_mode"] == state["default_mode"]
assert "ntp" not in client
assert client["dns"]["final"] == "dns-proxy"
assert client["dns"]["strategy"] == "ipv4_only"
assert client["dns"]["optimistic"] == {"enabled": True, "timeout": "1h"}
assert client["dns"]["timeout"] == "5s"
assert {item["tag"] for item in client["dns"]["servers"]} == {"fakeip", "dns-cn", "dns-proxy"}
assert next(item for item in client["dns"]["servers"] if item["tag"] == "dns-cn") == {"type": "https", "tag": "dns-cn", "server": "223.5.5.5"}
assert all(item.get("tag") in {"geosite-cn", "geoip-cn"} for item in client["route"]["rule_set"])
for host in ("googleapis.cn", "google.cn", "google.com.cn", "g.cn"):
    assert any(
        rule.get("outbound") == "✈️ Proxy"
        and isinstance(rule.get("domain_suffix"), list)
        and host in rule["domain_suffix"]
        for rule in client["route"]["rules"]
    )
assert any(
    isinstance(rule.get("ip_cidr"), list) and "149.154.160.0/20" in rule["ip_cidr"]
    for rule in client["route"]["rules"]
)
assert not any(
    isinstance(rule.get("ip_cidr"), list) and "95.161.64.0/20" in rule["ip_cidr"]
    for rule in client["route"]["rules"]
)
assert any(
    isinstance(rule.get("domain_suffix"), list) and "cn" in rule["domain_suffix"] and rule.get("outbound") == "🎯 direct"
    for rule in client["route"]["rules"]
)
assert next(
    index for index, rule in enumerate(client["route"]["rules"])
    if rule.get("outbound") == "✈️ Proxy" and "googleapis.cn" in rule.get("domain_suffix", [])
) < next(
    index for index, rule in enumerate(client["route"]["rules"])
    if rule.get("outbound") == "🎯 direct" and isinstance(rule.get("domain_suffix"), list) and "cn" in rule["domain_suffix"]
)
assert any(item.get("tag") == "fakeip" for item in client["dns"]["servers"])
assert client["route"]["default_http_client"] == "http-client-direct"
assert client["http_clients"] == [{"tag": "http-client-direct"}]
assert len(client["route"]["rule_set"]) == 2
rules_base = f"http://{state['public_ip']}:{state['subscription']['port']}/rules/"
for rule_set_entry in client["route"]["rule_set"]:
    assert rule_set_entry["url"] == rules_base + rule_set_entry["tag"] + ".srs"

assert mihomo["mode"] == "rule" and mihomo["ipv6"] is False and mihomo["allow-lan"] is False
assert "tun" not in mihomo
assert mihomo["dns"]["enable"] is True
assert mihomo["dns"]["enhanced-mode"] == "fake-ip"
assert mihomo["dns"]["ipv6"] is False
assert "fallback" not in mihomo["dns"]
assert "fallback-filter" not in mihomo["dns"]
assert mihomo["dns"]["nameserver"] == [
    "https://8.8.8.8/dns-query#Proxy",
    "https://1.1.1.1/dns-query#Proxy",
]
dns_policy = mihomo["dns"]["nameserver-policy"]
assert dns_policy["geosite:cn"] == ["223.5.5.5", "119.29.29.29"]
assert dns_policy["+.cn"] == ["223.5.5.5", "119.29.29.29"]
for host in ("google.cn", "google.com.cn", "g.cn", "googleapis.cn", "gstatic.cn", "ggpht.cn"):
    assert dns_policy[f"+.{host}"] == [
        "https://8.8.8.8/dns-query#Proxy",
        "https://1.1.1.1/dns-query#Proxy",
    ]
assert mihomo["dns"]["fake-ip-filter-mode"] == "rule"
fake_ip_filter = mihomo["dns"]["fake-ip-filter"]
assert "GEOSITE,google,fake-ip" in fake_ip_filter
assert "GEOSITE,telegram,fake-ip" in fake_ip_filter
assert "GEOSITE,cn,real-ip" in fake_ip_filter
assert "DOMAIN-SUFFIX,cn,real-ip" in fake_ip_filter
assert "MATCH,fake-ip" == fake_ip_filter[-1]
for host in ("google.cn", "google.com.cn", "g.cn", "googleapis.cn", "gstatic.cn", "ggpht.cn"):
    assert f"DOMAIN-SUFFIX,{host},fake-ip" in fake_ip_filter
    assert fake_ip_filter.index(f"DOMAIN-SUFFIX,{host},fake-ip") < fake_ip_filter.index("DOMAIN-SUFFIX,cn,real-ip")
assert len(mihomo["proxies"]) == 2
for proxy_item in mihomo["proxies"]:
    if proxy_item.get("type") == "vless":
        assert proxy_item.get("flow") == "xtls-rprx-vision"
        assert "smux" not in proxy_item
assert mihomo["proxies"][1]["fingerprint"] == state["hysteria2"]["cert_sha256"]
assert [item["name"] for item in mihomo["proxy-groups"]] == ["Proxy", "Auto"]
assert mihomo["proxy-groups"][0]["proxies"] == ["Auto", "SB-Reality", "SB-Hysteria2"]
assert mihomo["proxy-groups"][1]["type"] == "url-test"
assert mihomo["proxy-groups"][1]["interval"] == 60
assert mihomo["proxy-groups"][1]["tolerance"] == 50
assert mihomo["proxy-groups"][1]["proxies"] == ["SB-Reality", "SB-Hysteria2"]
mihomo_rule_set = mihomo["rules"]
assert "GEOSITE,google,Proxy" not in mihomo_rule_set
assert "GEOSITE,telegram,Telegram" not in mihomo_rule_set
assert "GEOSITE,youtube,YouTube" not in mihomo_rule_set
assert "GEOSITE,tencent,DIRECT" not in mihomo_rule_set
assert "DOMAIN-SUFFIX,google.com,Proxy" in mihomo_rule_set
for host in ("googleapis.cn", "google.cn", "google.com.cn", "g.cn"):
    assert f"DOMAIN-SUFFIX,{host},Proxy" in mihomo_rule_set
    assert mihomo_rule_set.index(f"DOMAIN-SUFFIX,{host},Proxy") < mihomo_rule_set.index("DOMAIN-SUFFIX,cn,DIRECT")
assert "DOMAIN-SUFFIX,telegram.org,Proxy" in mihomo_rule_set
assert "DOMAIN-SUFFIX,cn,DIRECT" in mihomo_rule_set
assert "IP-CIDR,149.154.160.0/20,Proxy,no-resolve" in mihomo_rule_set
assert "IP-CIDR6,2001:b28:f23d::/48,Proxy,no-resolve" in mihomo_rule_set
assert "AND,((NETWORK,UDP),(DST-PORT,443),(GEOSITE,google)),REJECT" in mihomo_rule_set
assert "AND,((NETWORK,UDP),(DST-PORT,443)),REJECT" in mihomo_rule_set
assert mihomo_rule_set.index("DOMAIN-SUFFIX,googleapis.cn,Proxy") < mihomo_rule_set.index("GEOSITE,cn,DIRECT")
assert mihomo_rule_set[-1] == "MATCH,Proxy"

encoded = open(os.path.join(out_dir, "shadowrocket.txt"), encoding="ascii").read().strip()
decoded = base64.b64decode(encoded, validate=True).decode("utf-8")
lines = [line for line in decoded.splitlines() if line]
assert len(lines) == 1 and lines[0].startswith("vless://") and "hysteria2" not in decoded.lower()
parsed = urlsplit(lines[0])
params = parse_qs(parsed.query, strict_parsing=True)
for key, expected in {
    "encryption": "none",
    "security": "reality",
    "sni": state["reality"]["target"],
    "fp": state["reality"]["fingerprint"],
    "pbk": state["reality"]["public_key"],
    "sid": state["reality"]["short_id"],
    "type": "tcp",
    "flow": "xtls-rprx-vision",
}.items():
    assert params.get(key) == [expected], key
assert "mux" not in params
caddy = open(os.path.join(out_dir, "Caddyfile"), encoding="utf-8").read()
assert state["subscription"]["token"] not in caddy
assert "browse" not in caddy and "admin off" in caddy and "output discard" in caddy
assert "handle_path /rules/*" in caddy
assert "root * /var/lib/sb/rules" in caddy
assert "root * /var/lib/sb/sub" in caddy
PY
        die "渲染内容语义校验失败；未发布任何文件。"
    fi

    server_for_check="$out_dir/config.json"
    if [[ -n "${SB_VALIDATE_CERT_DIR:-}" ]]; then
        tmp_caddy="$(make_tmp)"
        server_for_check="$tmp_caddy/config.json"
        jq --arg cert "$SB_VALIDATE_CERT_DIR/hy2.crt" \
            --arg key "$SB_VALIDATE_CERT_DIR/hy2.key" \
            '(.inbounds[] | select(.type == "hysteria2") | .tls.certificate_path) = $cert |
             (.inbounds[] | select(.type == "hysteria2") | .tls.key_path) = $key' \
            "$out_dir/config.json" > "$server_for_check" ||
            die "无法准备含待轮换证书的服务端校验配置。"
        chmod 600 "$server_for_check"
    fi
    "$sb_bin" check -c "$server_for_check" >/dev/null 2>&1 ||
        die "sing-box 服务端配置校验失败。"
    "$sb_bin" check -c "$out_dir/sing-box.json" >/dev/null 2>&1 ||
        die "sing-box 客户端配置校验失败。"

    if command -v caddy >/dev/null 2>&1; then
        tmp_caddy="$(make_tmp)"
        cp -- "$out_dir/Caddyfile" "$tmp_caddy/Caddyfile"
        chmod 600 "$tmp_caddy/Caddyfile"
        caddy validate --config "$tmp_caddy/Caddyfile" --adapter caddyfile >/dev/null 2>&1 ||
            die "Caddyfile 校验失败。"
    elif [[ "${SB_VALIDATE_CADDY_REQUIRED:-0}" == "1" ]]; then
        die "找不到 caddy，无法完成发布前校验。"
    fi
}

certificate_metadata() {
    local cert_file="$1" metadata_out="$2"
    if ! python3 - "$cert_file" "$metadata_out" <<'PY'; then
import base64
import hashlib
import json
import subprocess
import sys

cert_path, output_path = sys.argv[1:]
with open(cert_path, "rb") as handle:
    certificate_pem = handle.read()
try:
    public_pem = subprocess.run(
        ["openssl", "x509", "-pubkey", "-noout"], input=certificate_pem, check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout
    public_der = subprocess.run(
        ["openssl", "pkey", "-pubin", "-outform", "DER"], input=public_pem, check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout
    certificate_der = subprocess.run(
        ["openssl", "x509", "-outform", "DER"], input=certificate_pem, check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    ).stdout
    metadata = {
        "cert_public_key_sha256": base64.b64encode(hashlib.sha256(public_der).digest()).decode("ascii"),
        "cert_sha256": hashlib.sha256(certificate_der).hexdigest(),
    }
    with open(output_path, "w", encoding="utf-8") as handle:
        json.dump(metadata, handle, separators=(",", ":"))
except Exception as exc:
    print("[ERROR] 无法计算证书固定值；未输出密钥内容。", file=sys.stderr)
    raise SystemExit(1) from exc
PY
        die "无法计算证书固定值。"
    fi
    chmod 600 "$metadata_out"
}

prepare_state_for_publish() {
    local input_state="$1" work_dir="$2"
    cp -- "$input_state" "$work_dir/final-state.json"
    chmod 600 "$work_dir/final-state.json"
    local pending
    pending="$(jq -r '.hysteria2.cert_pending' "$input_state")"
    if [[ "$pending" == "true" ]]; then
        local sni
        sni="$(jq -r '.hysteria2.sni' "$input_state")"
        generate_hy2_certificate "$sni" "$work_dir/hy2.key" "$work_dir/hy2.crt" "$work_dir/cert-meta.json"
        if ! python3 - "$work_dir/final-state.json" "$work_dir/cert-meta.json" <<'PY'; then
import json
import os
import sys
import tempfile

state_path, metadata_path = sys.argv[1:]
with open(state_path, "r", encoding="utf-8") as handle:
    state = json.load(handle)
with open(metadata_path, "r", encoding="utf-8") as handle:
    metadata = json.load(handle)
state["hysteria2"].update(metadata)
state["hysteria2"]["cert_pending"] = False
directory = os.path.dirname(state_path)
fd, temporary = tempfile.mkstemp(prefix=".state.", dir=directory)
try:
    with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(state, handle, ensure_ascii=False, indent=2)
        handle.write("\n")
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(temporary, 0o600)
    os.replace(temporary, state_path)
except Exception:
    try:
        os.unlink(temporary)
    except FileNotFoundError:
        pass
    raise
PY
            die "无法记录新证书固定值；未发布任何文件。"
        fi
    fi
}

atomic_install_file() {
    local source="$1" destination="$2" mode="$3" owner="$4" group="$5" temporary
    temporary="$(mktemp "$(dirname -- "$destination")/.sb.tmp.XXXXXXXX")"
    if ! cp -- "$source" "$temporary"; then
        rm -f -- "$temporary"
        return 1
    fi
    if ! chmod "$mode" "$temporary" || ! chown "$owner:$group" "$temporary"; then
        rm -f -- "$temporary"
        return 1
    fi
    if ! mv -f -- "$temporary" "$destination"; then
        rm -f -- "$temporary"
        return 1
    fi
}

rule_set_repo_for() {
    case "$1" in
        geoip-cn) printf 'sing-geoip\n' ;;
        *) printf 'sing-geosite\n' ;;
    esac
}

rule_set_upstream_url() {
    local tag="$1" repo
    case "$tag" in
        geosite-cn)
            printf 'https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geosite/cn.srs\n'
            return 0
            ;;
        geoip-cn)
            printf 'https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip/cn.srs\n'
            return 0
            ;;
    esac
    repo="$(rule_set_repo_for "$tag")"
    printf 'https://testingcf.jsdelivr.net/gh/SagerNet/%s@rule-set/%s.srs\n' "$repo" "$tag"
}

rule_set_fallback_url() {
    local tag="$1" repo
    case "$tag" in
        geosite-cn)
            printf 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo/geosite/cn.srs\n'
            return 0
            ;;
        geoip-cn)
            printf 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo/geoip/cn.srs\n'
            return 0
            ;;
    esac
    repo="$(rule_set_repo_for "$tag")"
    printf 'https://raw.githubusercontent.com/SagerNet/%s/rule-set/%s.srs\n' "$repo" "$tag"
}

rule_sets_ready() {
    local tag
    [[ "$(cat -- "$RULE_SOURCE_MARKER" 2>/dev/null || true)" == "$RULE_SOURCE_VERSION" ]] || return 1
    for tag in "${RULE_SET_TAGS[@]}"; do
        [[ -s "$RULES_DIR/$tag.srs" ]] || return 1
        [[ "$(head -c 3 -- "$RULES_DIR/$tag.srs")" == "SRS" ]] || return 1
    done
    return 0
}

download_rule_sets() {
    local out="$1" tag tmp primary fallback
    [[ -d "$out" ]] || return 1
    for tag in "${RULE_SET_TAGS[@]}"; do
        tmp="$out/.$tag.srs.tmp"
        primary="$(rule_set_upstream_url "$tag")"
        fallback="$(rule_set_fallback_url "$tag")"
        rm -f -- "$tmp"
        if ! curl -fsSL --connect-timeout 10 --max-time 30 --retry 2 --retry-delay 2 --retry-all-errors \
            -o "$tmp" "$primary" 2>/dev/null; then
            warn "规则集 ${tag} 主源下载失败，尝试回退源..."
            if ! curl -fsSL --connect-timeout 10 --max-time 30 --retry 2 --retry-delay 2 --retry-all-errors \
                -o "$tmp" "$fallback" 2>/dev/null; then
                warn "规则集 ${tag} 回退源下载也失败。"
                rm -f -- "$tmp"
                return 1
            fi
        fi
        if [[ ! -s "$tmp" || "$(head -c 3 -- "$tmp")" != "SRS" ]]; then
            warn "规则集 ${tag} 校验失败：文件为空或缺少 SRS 文件头。"
            rm -f -- "$tmp"
            return 1
        fi
        if [[ -x "$SING_BOX_BIN" ]] &&
            ! "$SING_BOX_BIN" rule-set decompile "$tmp" -o /dev/null >/dev/null 2>&1; then
            warn "规则集 ${tag} 校验失败：sing-box rule-set decompile 未通过。"
            rm -f -- "$tmp"
            return 1
        fi
        chmod 600 "$tmp" || {
            rm -f -- "$tmp"
            return 1
        }
        mv -f -- "$tmp" "$out/$tag.srs" || return 1
    done
    return 0
}

install_rule_sets() {
    local src="$1" tag
    install -d -m 750 -o root -g caddy "$RULES_DIR" || return 1
    for tag in "${RULE_SET_TAGS[@]}"; do
        [[ -s "$src/$tag.srs" ]] || return 1
        atomic_install_file "$src/$tag.srs" "$RULES_DIR/$tag.srs" 640 root caddy || return 1
    done
    printf '%s\n' "$RULE_SOURCE_VERSION" > "$src/rule-source" || return 1
    atomic_install_file "$src/rule-source" "$RULE_SOURCE_MARKER" 600 root root || return 1
    return 0
}

ensure_rule_sets() {
    local dir
    if rule_sets_ready; then
        return 0
    fi
    dir="$(make_tmp)/rules"
    install -d -m 700 -o root -g root "$dir" || die "无法创建规则集临时目录。"
    say "VPS 正在下载客户端规则集（2 个）..."
    download_rule_sets "$dir" || die "无法下载客户端规则集；现有规则未发布。"
    install_rule_sets "$dir" || die "无法安装客户端规则集；现有规则未发布。"
    ok "客户端规则集已下载并托管到 $RULES_DIR"
}

refresh_rule_sets() {
    local dir
    dir="$(make_tmp)/rules"
    install -d -m 700 -o root -g root "$dir" || die "无法创建规则集临时目录。"
    say "刷新客户端规则集..."
    download_rule_sets "$dir" || die "规则集下载失败；保留现有规则。"
    install_rule_sets "$dir" || die "规则集安装失败；请检查 $RULES_DIR。"
    ok "客户端规则集已刷新。"
}

install_packages() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends \
        curl ca-certificates jq caddy openssl tar gzip \
        python3 python3-yaml iproute2
    command -v systemctl >/dev/null 2>&1 || die "systemctl 不可用。"
    id caddy >/dev/null 2>&1 || die "Ubuntu caddy 包未创建 caddy 系统用户。"
}

backup_preexisting_configuration() {
    local stage caddyfile_present=false sing_box_present=false
    if [[ -e "$ORIGINAL_BACKUP" || -L "$ORIGINAL_BACKUP" ]]; then
        if [[ -d "$ORIGINAL_BACKUP" && ! -L "$ORIGINAL_BACKUP" &&
            -f "$ORIGINAL_BACKUP/original-manifest.json" && ! -L "$ORIGINAL_BACKUP/original-manifest.json" ]]; then
            ok "检测到首次安装前原始配置备份；保留该备份且不覆盖。"
            return 0
        fi
        return 1
    fi

    install -d -m 700 -o root -g root "$SNAPSHOT_ROOT" || return 1
    stage="$(mktemp -d "$SNAPSHOT_ROOT/.original.XXXXXXXX")" || return 1
    chmod 700 "$stage" || return 1
    if [[ -e "$CADDYFILE" || -L "$CADDYFILE" ]]; then
        cp -a -- "$CADDYFILE" "$stage/Caddyfile" || {
            rm -rf -- "$stage"
            return 1
        }
        caddyfile_present=true
    fi
    if [[ -e /etc/sing-box || -L /etc/sing-box ]]; then
        cp -a -- /etc/sing-box "$stage/sing-box" || {
            rm -rf -- "$stage"
            return 1
        }
        sing_box_present=true
    fi
    chmod -R go-rwx -- "$stage" || {
        rm -rf -- "$stage"
        return 1
    }
    printf '%s\n' \
        '{' \
        '  "schema": 1,' \
        "  \"created_at\": \"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"," \
        "  \"caddyfile_present\": $caddyfile_present," \
        "  \"sing_box_path_present\": $sing_box_present" \
        '}' \
        > "$stage/original-manifest.json" || {
        rm -rf -- "$stage"
        return 1
    }
    chmod 600 "$stage/original-manifest.json" || {
        rm -rf -- "$stage"
        return 1
    }
    mv -T -- "$stage" "$ORIGINAL_BACKUP" || {
        rm -rf -- "$stage"
        return 1
    }
    ok "已备份安装前原始 Caddyfile 与 /etc/sing-box（存在时）；备份位于 /var/backups/sb/original-config。"
}

install_sing_box_binary() {
    local arch expected archive url temp extracted actual
    arch="$(host_arch)"
    if [[ "$arch" == "amd64" ]]; then
        expected="$SING_BOX_AMD64_SHA256"
    else
        expected="$SING_BOX_ARM64_SHA256"
    fi
    url="https://github.com/SagerNet/sing-box/releases/download/v${SING_BOX_VERSION}/sing-box-${SING_BOX_VERSION}-linux-${arch}.tar.gz"
    temp="$(make_tmp)"
    archive="$temp/sing-box.tar.gz"
    say "下载官方 sing-box ${SING_BOX_VERSION}（${arch}）..."
    curl -fL --retry 3 --retry-delay 2 --retry-all-errors \
        --connect-timeout 10 --max-time 300 --speed-limit 1024 --speed-time 30 \
        -o "$archive" "$url" ||
        die "下载 sing-box 官方发布包失败。"
    actual="$(sha256sum "$archive" | awk '{print $1}')"
    [[ "$actual" == "$expected" ]] || die "sing-box 发布包 SHA256 不匹配，拒绝安装。"
    tar -xzf "$archive" -C "$temp" ||
        die "无法解压已校验的 sing-box 发布包。"
    extracted="$temp/sing-box-${SING_BOX_VERSION}-linux-${arch}/sing-box"
    [[ -f "$extracted" && ! -L "$extracted" ]] || die "官方发布包中缺少预期二进制。"
    atomic_install_file "$extracted" "$SING_BOX_BIN" 755 root root ||
        die "无法安装 /usr/local/bin/sing-box。"
    "$SING_BOX_BIN" version 2>/dev/null | grep -Fq "version ${SING_BOX_VERSION}" ||
        die "已安装 sing-box 的版本不是 ${SING_BOX_VERSION}。"
    ok "sing-box ${SING_BOX_VERSION} 已校验并安装。"
}

configure_clock_and_network() {
    timedatectl set-timezone Asia/Shanghai || die "无法设置时区 Asia/Shanghai。"
    timedatectl set-ntp true || die "无法开启 systemd NTP 校时。"

    printf '%s\n' 'tcp_bbr' > /etc/modules-load.d/sb-bbr.conf
    chmod 644 /etc/modules-load.d/sb-bbr.conf
    modprobe tcp_bbr || die "内核无法加载 tcp_bbr 模块。"
    printf '%s\n' \
        '# Managed by SB' \
        'net.core.default_qdisc=fq' \
        'net.ipv4.tcp_congestion_control=bbr' \
        > /etc/sysctl.d/99-sb-bbr.conf
    printf '%s\n' \
        '# Managed by SB' \
        'net.ipv6.conf.all.disable_ipv6=1' \
        'net.ipv6.conf.default.disable_ipv6=1' \
        'net.ipv6.conf.lo.disable_ipv6=1' \
        > /etc/sysctl.d/99-sb-disable-ipv6.conf
    chmod 644 /etc/sysctl.d/99-sb-bbr.conf /etc/sysctl.d/99-sb-disable-ipv6.conf
    sysctl -p /etc/sysctl.d/99-sb-bbr.conf >/dev/null ||
        die "应用 BBR sysctl 参数失败。"
    sysctl -p /etc/sysctl.d/99-sb-disable-ipv6.conf >/dev/null ||
        die "应用 IPv6 禁用参数失败。"
    [[ "$(cat /proc/sys/net/ipv4/tcp_congestion_control)" == "bbr" ]] ||
        die "BBR 未生效。"
}

ensure_ufw_disabled() {
    if command -v ufw >/dev/null 2>&1; then
        ufw --force disable >/dev/null || return 1
    fi
    return 0
}

configure_ufw() {
    if ! command -v ufw >/dev/null 2>&1; then
        say "UFW 未安装，跳过关闭。"
        return 0
    fi
    ensure_ufw_disabled || die "无法关闭 UFW。"
    ok "UFW 已关闭；端口由 AWS 安全组管理。"
}

prepare_directories() {
    install -d -m 700 -o root -g root "$STATE_DIR"
    install -d -m 700 -o root -g root "$SERVER_CONFIG_DIR"
    install -d -m 750 -o root -g caddy "$SB_LIB_DIR"
    install -d -m 750 -o root -g caddy "$SUB_ROOT"
    install -d -m 750 -o root -g caddy "$RULES_DIR"
    install -d -m 700 -o root -g root "$SNAPSHOT_ROOT"
    install -d -m 755 -o root -g root /etc/caddy
    install -d -m 755 -o root -g root /etc/systemd/system
}

install_sing_box_unit() {
    local temporary
    temporary="$(mktemp /etc/systemd/system/.sing-box.service.XXXXXXXX)"
    printf '%s\n' \
        '[Unit]' \
        'Description=sing-box SB server' \
        'Wants=network-online.target' \
        'After=network-online.target' \
        '' \
        '[Service]' \
        'Type=simple' \
        "ExecStart=$SING_BOX_BIN run -c $SERVER_CONFIG" \
        'Restart=on-failure' \
        'RestartSec=3' \
        'LimitNOFILE=1048576' \
        'NoNewPrivileges=true' \
        'PrivateTmp=true' \
        'ProtectHome=true' \
        'ProtectSystem=full' \
        '' \
        '[Install]' \
        'WantedBy=multi-user.target' \
        > "$temporary"
    chmod 644 "$temporary"
    chown root:root "$temporary"
    mv -f -- "$temporary" "$SING_BOX_SERVICE"
    systemctl daemon-reload
    systemctl enable sing-box.service >/dev/null
    systemctl enable caddy.service >/dev/null
}

install_rules_timer() {
    local temporary
    temporary="$(mktemp /etc/systemd/system/.sb-rules.service.XXXXXXXX)"
    printf '%s\n' \
        '[Unit]' \
        'Description=Refresh SB client rule sets' \
        'Wants=network-online.target' \
        'After=network-online.target' \
        '' \
        '[Service]' \
        'Type=oneshot' \
        'ExecStart=/usr/local/bin/sb rules refresh' \
        > "$temporary"
    chmod 644 "$temporary"
    chown root:root "$temporary"
    mv -f -- "$temporary" "$RULES_SERVICE"

    temporary="$(mktemp /etc/systemd/system/.sb-rules.timer.XXXXXXXX)"
    printf '%s\n' \
        '[Unit]' \
        'Description=Daily refresh of SB client rule sets' \
        '' \
        '[Timer]' \
        'OnCalendar=*-*-* 04:17:00' \
        'RandomizedDelaySec=900' \
        'Persistent=true' \
        'Unit=sb-rules.service' \
        '' \
        '[Install]' \
        'WantedBy=timers.target' \
        > "$temporary"
    chmod 644 "$temporary"
    chown root:root "$temporary"
    mv -f -- "$temporary" "$RULES_TIMER"

    systemctl daemon-reload
    systemctl enable --now sb-rules.timer >/dev/null
}

install_self() {
    local source destination temporary
    source="$(canonical_path "$0")"
    destination="$(canonical_path "$SELF_PATH" 2>/dev/null || true)"
    if [[ -n "$destination" && "$source" == "$destination" ]]; then
        chmod 755 "$SELF_PATH"
        return 0
    fi
    temporary="$(mktemp /usr/local/bin/.sb.XXXXXXXX)"
    cp -- "$source" "$temporary"
    chmod 755 "$temporary"
    chown root:root "$temporary"
    mv -f -- "$temporary" "$SELF_PATH"
    ok "命令已安装：$SELF_PATH"
}

snapshot_validate() {
    local snapshot="$1"
    python3 - "$snapshot" <<'PY'
import hashlib
import json
import os
import re
import sys

root = os.path.abspath(sys.argv[1])
manifest_path = os.path.join(root, "manifest.json")

def fail(message):
    raise SystemExit("快照校验失败：" + message)

try:
    with open(manifest_path, "r", encoding="utf-8") as handle:
        manifest = json.load(handle)
except Exception:
    fail("manifest.json 不存在或损坏")
if manifest.get("schema") != 1:
    fail("manifest schema")
entries = manifest.get("files")
if not isinstance(entries, list) or not entries:
    fail("manifest files")
listed = {}
for entry in entries:
    if not isinstance(entry, dict):
        fail("manifest entry")
    path = entry.get("path")
    digest = entry.get("sha256")
    if not isinstance(path, str) or not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        fail("manifest 字段")
    normalized = os.path.normpath(path)
    if path.startswith("/") or normalized != path or path == ".." or path.startswith("../") or "\\" in path:
        fail("manifest 路径")
    if path in listed:
        fail("manifest 重复路径")
    listed[path] = digest

actual = set()
for directory, dirs, files in os.walk(root, followlinks=False):
    for name in dirs + files:
        full = os.path.join(directory, name)
        if os.path.islink(full):
            fail("快照包含符号链接")
    for name in files:
        relative = os.path.relpath(os.path.join(directory, name), root).replace(os.sep, "/")
        if relative == "manifest.json":
            continue
        actual.add(relative)
if actual != set(listed):
    fail("文件清单与目录不一致")
for relative, expected in listed.items():
    full = os.path.join(root, *relative.split("/"))
    digest = hashlib.sha256()
    with open(full, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected:
        fail("文件哈希不匹配：" + relative)

required = {"state.json", "applied-state.json", "config.json", "Caddyfile", "hy2.crt", "hy2.key"}
if not required.issubset(actual):
    fail("缺少必要文件")
try:
    state = json.load(open(os.path.join(root, "state.json"), encoding="utf-8"))
    applied = json.load(open(os.path.join(root, "applied-state.json"), encoding="utf-8"))
except Exception:
    fail("状态 JSON")
token = applied.get("subscription", {}).get("token", "")
if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9_-]{16,128}", token):
    fail("token")
token_files = {
    f"sub/{token}/sing-box.json",
    f"sub/{token}/mihomo.yaml",
    f"sub/{token}/shadowrocket.txt",
}
if not token_files.issubset(actual):
    fail("缺少订阅文件")
if any(path.startswith("sub/") and path not in token_files for path in actual):
    fail("存在不属于当前 token 的订阅文件")
if state.get("subscription", {}).get("token") == "":
    fail("state token")
PY
}

create_snapshot() {
    local snapshot="$1" id="$2" state_source="${3:-$STATE_FILE}" temporary
    [[ ! -e "$snapshot" ]] || return 1
    install -d -m 700 -o root -g root "$snapshot"
    cp -- "$state_source" "$snapshot/state.json" || return 1
    cp -- "$APPLIED_STATE" "$snapshot/applied-state.json" || return 1
    cp -- "$SERVER_CONFIG" "$snapshot/config.json" || return 1
    cp -- "$CADDYFILE" "$snapshot/Caddyfile" || return 1
    cp -- "$HY2_CERT" "$snapshot/hy2.crt" || return 1
    cp -- "$HY2_KEY" "$snapshot/hy2.key" || return 1
    install -d -m 750 -o root -g root "$snapshot/sub" || return 1
    cp -a -- "$SUB_ROOT/." "$snapshot/sub/" || return 1
    chmod -R go-rwx "$snapshot"
    python3 - "$snapshot" "$id" <<'PY' || return 1
import datetime
import hashlib
import json
import os
import sys

root, identifier = sys.argv[1:]
files = []
for directory, _, names in os.walk(root, followlinks=False):
    for name in sorted(names):
        full = os.path.join(directory, name)
        relative = os.path.relpath(full, root).replace(os.sep, "/")
        if relative == "manifest.json":
            continue
        digest = hashlib.sha256()
        with open(full, "rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        files.append({"path": relative, "sha256": digest.hexdigest()})
files.sort(key=lambda item: item["path"])
manifest = {
    "schema": 1,
    "id": identifier,
    "created_at": datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"),
    "files": files,
}
with open(os.path.join(root, "manifest.json"), "w", encoding="utf-8", newline="\n") as handle:
    json.dump(manifest, handle, ensure_ascii=False, indent=2)
    handle.write("\n")
os.chmod(os.path.join(root, "manifest.json"), 0o600)
PY
    snapshot_validate "$snapshot" || return 1
}

snapshot_id_new() {
    printf '%s-%s\n' "$(date -u +%Y%m%dT%H%M%SZ)" "$(openssl rand -hex 3)"
}

reset_subscription_directory() {
    [[ "$(canonical_path "$SUB_ROOT")" == "$SUB_ROOT" && ! -L "$SUB_ROOT" ]] || return 1
    find "$SUB_ROOT" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
}

restore_snapshot_payload() {
    local snapshot="$1" restore_dir
    snapshot_validate "$snapshot" || return 1
    atomic_install_file "$snapshot/applied-state.json" "$STATE_FILE" 600 root root || return 1
    atomic_install_file "$snapshot/applied-state.json" "$APPLIED_STATE" 600 root root || return 1
    atomic_install_file "$snapshot/config.json" "$SERVER_CONFIG" 600 root root || return 1
    atomic_install_file "$snapshot/Caddyfile" "$CADDYFILE" 644 root root || return 1
    atomic_install_file "$snapshot/hy2.crt" "$HY2_CERT" 600 root root || return 1
    atomic_install_file "$snapshot/hy2.key" "$HY2_KEY" 600 root root || return 1
    restore_dir="$(mktemp -d /var/lib/sb/.restore.XXXXXXXX)" || return 1
    cp -a -- "$snapshot/sub/." "$restore_dir/" || {
        rm -rf -- "$restore_dir"
        return 1
    }
    chown root:caddy "$restore_dir"
    chmod 750 "$restore_dir"
    find "$restore_dir" -type d -exec chown root:caddy {} + -exec chmod 750 {} + || return 1
    find "$restore_dir" -type f -exec chown root:caddy {} + -exec chmod 640 {} + || return 1
    reset_subscription_directory || return 1
    find "$restore_dir" -mindepth 1 -maxdepth 1 -exec mv -t "$SUB_ROOT" -- {} + || return 1
    rmdir -- "$restore_dir" || return 1
}

wait_service_active() {
    local service="$1" attempt
    for ((attempt = 0; attempt < 40; attempt++)); do
        systemctl is-active --quiet "$service" && return 0
        sleep 0.25
    done
    return 1
}

curl_subscription_once() {
    local token="$1" filename="$2" port="$3" url code
    url="http://127.0.0.1:${port}/${token}/${filename}"
    code="$(printf 'url = "%s"\n' "$url" |
        curl --config - -fsS --noproxy '*' --connect-timeout 2 --max-time 5 \
            -o /dev/null -w '%{http_code}' 2>/dev/null || true)"
    unset url
    [[ "$code" == "200" ]]
}

curl_rule_set_once() {
    local tag="$1" port="$2" url code
    url="http://127.0.0.1:${port}/rules/${tag}.srs"
    code="$(printf 'url = "%s"\n' "$url" |
        curl --config - -fsS --noproxy '*' --connect-timeout 2 --max-time 5 \
            -o /dev/null -w '%{http_code}' 2>/dev/null || true)"
    unset url
    [[ "$code" == "200" ]]
}

check_subscriptions_http() {
    local state_file="$1" attempt file tag
    local token port
    token="$(jq -r '.subscription.token' "$state_file")"
    port="$(jq -r '.subscription.port' "$state_file")"
    for ((attempt = 0; attempt < 20; attempt++)); do
        local good=1
        for file in sing-box.json mihomo.yaml shadowrocket.txt; do
            curl_subscription_once "$token" "$file" "$port" || good=0
        done
        if grep -q 'handle_path /rules/' "$CADDYFILE" 2>/dev/null; then
            for tag in "${RULE_SET_TAGS[@]}"; do
                curl_rule_set_once "$tag" "$port" || good=0
            done
        fi
        [[ "$good" == "1" ]] && return 0
        sleep 0.25
    done
    return 1
}

probe_client_outbound() {
    local tag="$1" render_dir="$2" sub_port="$3" probe_dir probe_port config log pid rc=1 attempt code
    probe_dir="$(make_tmp)"
    probe_port="$(python3 - <<'PY'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)" || return 1
    config="$probe_dir/config.json"
    log="$probe_dir/probe.log"
    jq --arg tag "$tag" --argjson port "$probe_port" '
        {log:{level:"error"},
         inbounds:[{type:"mixed",tag:"probe-in",listen:"127.0.0.1",listen_port:$port}],
         outbounds:[.outbounds[] | select(.tag == $tag) | .server = "127.0.0.1"],
         route:{final:$tag}}
    ' "$render_dir/sing-box.json" > "$config" || return 1
    "$SING_BOX_BIN" check -c "$config" >/dev/null 2>&1 || return 1
    "$SING_BOX_BIN" run -c "$config" >"$log" 2>&1 &
    pid=$!
    for attempt in 1 2 3; do
        code="$(env -u NO_PROXY -u no_proxy curl -sS -x "http://127.0.0.1:${probe_port}" \
            --connect-timeout 2 --max-time 3 -o /dev/null -w '%{http_code}' \
            "http://127.0.0.1:${sub_port}/" 2>/dev/null || true)"
        if [[ -n "$code" && "$code" != "000" ]]; then
            rc=0
            break
        fi
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.3
    done
    if [[ "$rc" == "0" ]] && ! env -u NO_PROXY -u no_proxy curl -fsS \
        -x "http://127.0.0.1:${probe_port}" --connect-timeout 2 --max-time 3 \
        -o /dev/null http://www.gstatic.com/generate_204 2>/dev/null; then
        warn "客户端探测 ${tag} 本机通路正常，但外部 gstatic 探测失败；可能是外网瞬断，不回滚。"
    fi
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    if [[ "$rc" != "0" ]]; then
        warn "客户端探测 ${tag} 失败；${log}：$(tail -n 2 "$log" 2>/dev/null | tr '\n' ' ')"
    fi
    return "$rc"
}

verify_client_protocols() {
    local render_dir="$1" state_file="$2" tag sub_port
    sub_port="$(jq -r '.subscription.port' "$state_file")"
    for tag in reality hysteria2; do
        probe_client_outbound "$tag" "$render_dir" "$sub_port" || return 1
    done
    return 0
}

check_live_service_stability() {
    local state_file="$1" reality_port hy2_port sub_port
    reality_port="$(jq -r '.reality.listen_port' "$state_file")"
    hy2_port="$(jq -r '.hysteria2.listen_port' "$state_file")"
    sub_port="$(jq -r '.subscription.port' "$state_file")"
    wait_service_active sing-box.service || return 1
    wait_service_active caddy.service || return 1
    sleep 2
    systemctl is-active --quiet sing-box.service || return 1
    systemctl is-active --quiet caddy.service || return 1
    ss -H -ltn "sport = :${reality_port}" | grep -q . || return 1
    ss -H -lun "sport = :${hy2_port}" | grep -q . || return 1
    ss -H -ltn "sport = :${sub_port}" | grep -q . || return 1
}

deploy_render_dir() {
    local work_dir="$1" final_state="$2" has_new_cert="$3" cert_source_dir="${4:-$1}"
    local token publish_root new_dir old_dir item base cert_pub key_pub cert_meta
    token="$(jq -r '.subscription.token' "$final_state")"
    if [[ "$has_new_cert" == "1" ]]; then
        [[ -s "$cert_source_dir/hy2.key" && -s "$cert_source_dir/hy2.crt" ]] || return 1
        cert_pub="$(make_tmp)/cert.pub"
        key_pub="$(make_tmp)/key.pub"
        cert_meta="$(make_tmp)/cert-meta.json"
        openssl x509 -in "$cert_source_dir/hy2.crt" -pubkey -noout > "$cert_pub" 2>/dev/null || return 1
        openssl pkey -in "$cert_source_dir/hy2.key" -pubout > "$key_pub" 2>/dev/null || return 1
        cmp -s -- "$cert_pub" "$key_pub" || return 1
        certificate_metadata "$cert_source_dir/hy2.crt" "$cert_meta" || return 1
        jq -e --slurpfile meta "$cert_meta"             '.hysteria2.cert_sha256 == $meta[0].cert_sha256 and .hysteria2.cert_public_key_sha256 == $meta[0].cert_public_key_sha256'             "$final_state" >/dev/null || return 1
        atomic_install_file "$cert_source_dir/hy2.key" "$HY2_KEY" 600 root root || return 1
        atomic_install_file "$cert_source_dir/hy2.crt" "$HY2_CERT" 600 root root || return 1
    fi
    atomic_install_file "$work_dir/config.json" "$SERVER_CONFIG" 600 root root || return 1
    atomic_install_file "$work_dir/Caddyfile" "$CADDYFILE" 644 root root || return 1

    publish_root="$(mktemp -d /var/lib/sb/.publish.XXXXXXXX)" || return 1
    chown root:root "$publish_root"
    chmod 700 "$publish_root"
    new_dir="$publish_root/new/$token"
    old_dir="$publish_root/old"
    install -d -m 750 -o root -g caddy "$publish_root/new" "$new_dir" "$old_dir" || return 1
    for item in sing-box.json mihomo.yaml shadowrocket.txt; do
        cp -- "$work_dir/$item" "$new_dir/$item" || return 1
        chown root:caddy "$new_dir/$item" || return 1
        chmod 640 "$new_dir/$item" || return 1
    done
    shopt -s nullglob dotglob
    for item in "$SUB_ROOT"/*; do
        base="$(basename -- "$item")"
        [[ "$base" != "." && "$base" != ".." ]] || continue
        mv -- "$item" "$old_dir/$base" || {
            shopt -u nullglob dotglob
            return 1
        }
    done
    shopt -u nullglob dotglob
    mv -- "$new_dir" "$SUB_ROOT/$token" || return 1
    chown root:caddy "$SUB_ROOT/$token"
    chmod 750 "$SUB_ROOT/$token"

    systemctl restart sing-box.service || return 1
    systemctl restart caddy.service || return 1
    wait_service_active sing-box.service || return 1
    wait_service_active caddy.service || return 1
    check_subscriptions_http "$final_state" || return 1
    check_live_service_stability "$final_state" || return 1
    verify_client_protocols "$work_dir" "$final_state" || return 1

    atomic_install_file "$final_state" "$STATE_FILE" 600 root root || return 1
    atomic_install_file "$final_state" "$APPLIED_STATE" 600 root root || return 1
    rm -rf -- "$publish_root"
}

verify_live_services() {
    local state_file="$1" verify_dir
    systemctl restart sing-box.service || return 1
    systemctl restart caddy.service || return 1
    wait_service_active sing-box.service || return 1
    wait_service_active caddy.service || return 1
    [[ -f "$SERVER_CONFIG" && ! -L "$SERVER_CONFIG" ]] || return 1
    "$SING_BOX_BIN" check -c "$SERVER_CONFIG" >/dev/null 2>&1 || return 1
    caddy validate --config "$CADDYFILE" --adapter caddyfile >/dev/null 2>&1 || return 1
    check_subscriptions_http "$state_file" || return 1
    check_live_service_stability "$state_file" || return 1
    verify_dir="$(make_tmp)/verify"
    render_state "$state_file" "$verify_dir" || return 1
    verify_client_protocols "$verify_dir" "$state_file" || return 1
}

restore_and_verify() {
    local snapshot="$1" snapshot_applied
    snapshot_validate "$snapshot" || return 1
    snapshot_applied="$(make_tmp)/applied-state.json"
    cp -- "$snapshot/applied-state.json" "$snapshot_applied"
    restore_snapshot_payload "$snapshot" || return 1
    ensure_ufw_disabled || return 1
    verify_live_services "$snapshot_applied"
}

prune_snapshots() {
    local count=0 item
    local -a snapshots=()
    shopt -s nullglob
    for item in "$SNAPSHOT_ROOT"/*; do
        [[ -d "$item" && ! -L "$item" && -f "$item/manifest.json" ]] || continue
        snapshots+=("$(basename -- "$item")")
    done
    shopt -u nullglob
    if [[ ${#snapshots[@]} -gt 0 ]]; then
        mapfile -t snapshots < <(printf '%s\n' "${snapshots[@]}" | sort -r)
        for item in "${snapshots[@]}"; do
            count=$((count + 1))
            if (( count > 10 )); then
                case "$item" in
                    *[!A-Za-z0-9_.-]*|.*) continue ;;
                esac
                rm -rf -- "${SNAPSHOT_ROOT:?}/$item"
            fi
        done
    fi
}

cleanup_failed_initial_publish() {
    local manifest="$ORIGINAL_BACKUP/original-manifest.json"
    local caddy_original=false sing_box_original=false restore_caddy=false manifest_valid=0
    local temp
    systemctl disable --now sing-box.service 2>/dev/null || true
    systemctl stop caddy.service 2>/dev/null || true
    if [[ -d "$ORIGINAL_BACKUP" && ! -L "$ORIGINAL_BACKUP" &&
        -f "$manifest" && ! -L "$manifest" ]] &&
        jq -e '(.schema == 1) and ((.caddyfile_present | type) == "boolean") and ((.sing_box_path_present | type) == "boolean")' \
            "$manifest" >/dev/null 2>&1; then
        caddy_original="$(jq -r '.caddyfile_present' "$manifest")"
        sing_box_original="$(jq -r '.sing_box_path_present' "$manifest")"
        manifest_valid=1
    fi
    if [[ "$manifest_valid" == "1" ]]; then
        if [[ "$sing_box_original" == "true" ]]; then
            rm -rf -- "$SERVER_CONFIG_DIR"
            cp -a -- "$ORIGINAL_BACKUP/sing-box" "$SERVER_CONFIG_DIR" || {
                warn "首次失败后恢复原始 /etc/sing-box 备份失败。"
                return 1
            }
        else
            rm -rf -- "$SERVER_CONFIG_DIR"
        fi
        if [[ "$caddy_original" == "true" ]]; then
            cp -a -- "$ORIGINAL_BACKUP/Caddyfile" "$CADDYFILE" || {
                warn "首次失败后恢复原始 Caddyfile 失败。"
                return 1
            }
            restore_caddy=true
        else
            rm -f -- "$CADDYFILE"
        fi
    else
        warn "无法验证安装前备份；停止服务并保留现有配置，未删除原文件。"
    fi
    reset_subscription_directory || warn "首次失败后清理订阅目录失败。"
    rm -f -- "$APPLIED_STATE" 2>/dev/null || true
    if [[ -f "$STATE_FILE" && ! -L "$STATE_FILE" ]]; then
        temp="$(make_tmp)/state-recovery.json"
        if jq '.hysteria2.cert_pending = true' "$STATE_FILE" > "$temp" 2>/dev/null; then
            chmod 600 "$temp"
            atomic_install_file "$temp" "$STATE_FILE" 600 root root || true
        fi
    fi
    systemctl daemon-reload 2>/dev/null || true
    if [[ "$restore_caddy" == "true" ]]; then
        systemctl enable --now caddy.service >/dev/null 2>&1 ||
            warn "原始 Caddyfile 已恢复，但 Caddy 启动失败。"
    fi
    return 0
}

perform_apply() {
    local allow_initial="$1"
    local work_dir final_state snapshot_id snapshot_dir had_snapshot=0 cert_generated=0
    require_state
    if [[ "$allow_initial" != "1" ]]; then
        require_applied
    fi
    [[ -x "$SING_BOX_BIN" ]] || die "缺少 /usr/local/bin/sing-box；请重新运行 install。"
    command -v caddy >/dev/null 2>&1 || die "缺少 Ubuntu caddy 包；请重新运行 install。"

    work_dir="$(make_tmp)"
    prepare_state_for_publish "$STATE_FILE" "$work_dir"
    final_state="$work_dir/final-state.json"
    [[ -f "$work_dir/hy2.crt" ]] && cert_generated=1
    validate_state_file "$final_state"
    if [[ "$cert_generated" == "0" ]]; then
        certificate_metadata "$HY2_CERT" "$work_dir/current-cert-meta.json"
        jq -e --slurpfile meta "$work_dir/current-cert-meta.json" \
            '.hysteria2.cert_sha256 == $meta[0].cert_sha256 and .hysteria2.cert_public_key_sha256 == $meta[0].cert_public_key_sha256' \
            "$final_state" >/dev/null ||
            die "当前 Hysteria2 证书与 state 固定值不一致；请运行 sb client rotate cert 后重试。"
    fi
    render_state "$final_state" "$work_dir/render"
    if [[ "$cert_generated" == "1" ]]; then
        SB_VALIDATE_CERT_DIR="$work_dir" SB_VALIDATE_CADDY_REQUIRED=1 \
            validate_render_dir "$work_dir/render" "$final_state"
    else
        SB_VALIDATE_CADDY_REQUIRED=1 validate_render_dir "$work_dir/render" "$final_state"
    fi
    ensure_ufw_disabled ||
        die "无法关闭 UFW；现有发布未改动。"
    ensure_rule_sets || die "无法下载或安装客户端规则集；现有发布未改动。"

    if [[ -f "$APPLIED_STATE" && ! -L "$APPLIED_STATE" ]]; then
        snapshot_id="$(snapshot_id_new)"
        snapshot_dir="$SNAPSHOT_ROOT/$snapshot_id"
        create_snapshot "$snapshot_dir" "$snapshot_id" "$APPLIED_STATE" ||
            die "无法创建发布前快照；为保护当前版本，已中止发布。"
        had_snapshot=1
    elif [[ "$allow_initial" != "1" ]]; then
        die "尚无成功发布的版本；请重新运行 sudo bash sb.sh install 恢复。"
    fi

    if deploy_render_dir "$work_dir/render" "$final_state" "$cert_generated" "$work_dir"; then
        if ! install_rules_timer; then
            warn "规则集自动更新定时器安装失败；可稍后重跑 sudo bash sb.sh install。"
        fi
        if [[ "$had_snapshot" == "1" ]]; then
            prune_snapshots || warn "发布成功，但裁剪旧快照时出现警告。"
        fi
        ok "新版本已发布并通过服务检查。"
        return 0
    fi

    find "$SB_LIB_DIR" -mindepth 1 -maxdepth 1 -type d -name '.publish.*' \
        -exec rm -rf -- {} + 2>/dev/null || true
    if [[ "$had_snapshot" == "1" ]]; then
        warn "新版本部署或检查失败，正在恢复发布前快照..."
        if restore_and_verify "$snapshot_dir"; then
            prune_snapshots || warn "自动回滚成功，但裁剪旧快照时出现警告。"
            die "发布失败；已自动回滚到发布前版本。请查看 sb logs / sb doctor 后重试。"
        fi
        die "发布失败，而且自动回滚后的服务检查也未通过；请立即运行 sb doctor 并保留 /var/backups/sb。"
    fi
    cleanup_failed_initial_publish || warn "首次发布失败后的清理未完全成功。"
    die "首次发布失败；已停止生成的服务、清理订阅并尝试恢复安装前配置。state.json 已保留；修复后重新运行 sudo bash sb.sh install。"
}

cmd_apply() {
    [[ $# -eq 0 ]] || die "用法：sb apply"
    require_runtime
    perform_apply 0
}

ensure_initial_certificate_exists() {
    local temporary metadata need_rotation=0
    metadata="$(make_tmp)/cert-meta.json"
    if [[ ! -s "$HY2_CERT" || ! -s "$HY2_KEY" ]] || ! certificate_metadata "$HY2_CERT" "$metadata"; then
        need_rotation=1
    elif ! jq -e --slurpfile meta "$metadata" \
        '.hysteria2.cert_sha256 == $meta[0].cert_sha256 and .hysteria2.cert_public_key_sha256 == $meta[0].cert_public_key_sha256' \
        "$STATE_FILE" >/dev/null; then
        need_rotation=1
    fi
    if [[ "$need_rotation" == "0" ]]; then
        return 0
    fi
    [[ ! -e "$APPLIED_STATE" ]] ||
        die "已发布版本的 Hysteria2 证书缺失或与 state 不一致；请先选择完整快照执行 sb rollback。"
    temporary="$(mktemp "$STATE_DIR/.state.XXXXXXXX")"
    jq '.hysteria2.cert_pending = true' "$STATE_FILE" > "$temporary"
    chmod 600 "$temporary"
    mv -f -- "$temporary" "$STATE_FILE"
}

cmd_install() {
    [[ $# -eq 0 ]] || die "用法：sudo bash sb.sh install"
    require_runtime
    host_arch >/dev/null
    backup_preexisting_configuration ||
        die "无法创建首次安装前原始配置备份；为避免覆盖现有配置，安装已中止。"
    install_packages
    install_sing_box_binary
    install_self
    configure_clock_and_network
    prepare_directories

    local sni="${SB_HY2_SNI:-www.apple.com}" reality_port hy2_port subscription_port
    validate_hostname "$sni" || die "SB_HY2_SNI 不是合法主机名；未修改状态。"

    if [[ ! -f "$STATE_FILE" ]]; then
        local public_ip target initial_state
        public_ip="$(select_public_ip)"
        target="$(choose_reality_target)"
        initial_state="$(mktemp "$STATE_DIR/.initial-state.XXXXXXXX")"
        create_initial_state "$initial_state" "$public_ip" "$target" "$sni"
        validate_state_file "$initial_state"
        chmod 600 "$initial_state"
        mv -f -- "$initial_state" "$STATE_FILE"
        ok "已生成初始状态（凭据未显示）。"
    else
        require_state
        ok "检测到现有 /etc/sb/state.json；保留现有凭据与配置参数。"
    fi

    ensure_initial_certificate_exists
    configure_ufw
    install_sing_box_unit

    if [[ -f "$APPLIED_STATE" ]]; then
        perform_apply 0
    else
        perform_apply 1
    fi
    systemctl enable --now caddy.service >/dev/null || die "无法启用并启动 Caddy。"
    systemctl enable --now sing-box.service >/dev/null || die "无法启用并启动 sing-box。"
    wait_service_active caddy.service || die "Caddy 最终状态不是 active。"
    wait_service_active sing-box.service || die "sing-box 最终状态不是 active。"
    reality_port="$(jq -r '.reality.listen_port' "$STATE_FILE")"
    hy2_port="$(jq -r '.hysteria2.listen_port' "$STATE_FILE")"
    subscription_port="$(jq -r '.subscription.port' "$STATE_FILE")"

    say ""
    ok "SB 安装完成。以下订阅链接含访问 token，请勿公开分享："
    cmd_links
    say ""
    say "AWS 安全组需放行：TCP 22（以及 sshd 的其他端口）、TCP ${reality_port}、UDP ${hy2_port}、TCP ${subscription_port}。"
    say "安全组不会被本工具修改。"
    say "客户端规则集由 VPS 下载并托管；每天自动刷新，也可运行 sudo sb rules refresh 手动刷新。"
    say "下一步：运行 sudo sb doctor 检查服务；运行 sudo sb 打开管理菜单。"
}

cmd_rollback_list() {
    local item id
    local -a snapshots=()
    shopt -s nullglob
    for item in "$SNAPSHOT_ROOT"/*; do
        [[ -d "$item" && ! -L "$item" && -f "$item/manifest.json" ]] || continue
        snapshots+=("$(basename -- "$item")")
    done
    shopt -u nullglob
    if [[ ${#snapshots[@]} -eq 0 ]]; then
        say "没有可用快照。"
        return 0
    fi
    mapfile -t snapshots < <(printf '%s\n' "${snapshots[@]}" | sort -r)
    say "可用快照（最新在前）："
    for id in "${snapshots[@]}"; do
        say "  $id"
    done
}

latest_snapshot() {
    local item
    local -a snapshots=()
    shopt -s nullglob
    for item in "$SNAPSHOT_ROOT"/*; do
        [[ -d "$item" && ! -L "$item" && -f "$item/manifest.json" ]] || continue
        snapshots+=("$(basename -- "$item")")
    done
    shopt -u nullglob
    [[ ${#snapshots[@]} -gt 0 ]] || return 1
    printf '%s\n' "${snapshots[@]}" | sort -r | head -n 1
}

credential_diff_labels() {
    local current="$1" target="$2" path label
    while IFS='|' read -r path label; do
        if ! jq -e --slurpfile current "$current" --arg path "$path" \
            'getpath($path | split(".")) == ($current[0] | getpath($path | split(".")))' \
            "$target" >/dev/null 2>&1; then
            printf '%s\n' "$label"
        fi
    done <<'EOF'
reality.uuid|Reality UUID
reality.short_id|Reality short_id
reality.public_key|Reality 公钥
reality.private_key|Reality 私钥
hysteria2.password|Hysteria2 密码
hysteria2.cert_sha256|Hysteria2 证书
hysteria2.cert_public_key_sha256|Hysteria2 证书公钥
hysteria2.sni|Hysteria2 SNI
subscription.token|订阅 token
EOF
}

rollback_keep_credentials() {
    local selected="$1"
    local target="$selected/applied-state.json" current="$APPLIED_STATE" merged
    [[ -f "$current" && ! -L "$current" ]] || return 1
    jq -e --slurpfile current "$current" \
        '.hysteria2.sni == $current[0].hysteria2.sni' "$target" >/dev/null 2>&1 || return 1
    merged="$(make_tmp)/rollback-state.json"
    jq --slurpfile current "$current" '
        .reality.uuid = $current[0].reality.uuid |
        .reality.short_id = $current[0].reality.short_id |
        .reality.public_key = $current[0].reality.public_key |
        .reality.private_key = $current[0].reality.private_key |
        .hysteria2.password = $current[0].hysteria2.password |
        .hysteria2.cert_sha256 = $current[0].hysteria2.cert_sha256 |
        .hysteria2.cert_public_key_sha256 = $current[0].hysteria2.cert_public_key_sha256 |
        .hysteria2.cert_pending = false |
        .subscription.token = $current[0].subscription.token
    ' "$target" > "$merged" || return 1
    chmod 600 "$merged"
    atomic_install_file "$merged" "$STATE_FILE" 600 root root || return 1
    if ( perform_apply 0 ); then
        return 0
    fi
    atomic_install_file "$APPLIED_STATE" "$STATE_FILE" 600 root root || true
    return 1
}

cmd_rollback() {
    require_runtime
    if [[ $# -eq 1 && "$1" == "--list" ]]; then
        cmd_rollback_list
        return 0
    fi
    [[ $# -le 1 ]] || die "用法：sb rollback [快照] | sb rollback --list"
    local requested="${1:-}" selected txn safe_snapshot safe_id draft_file snapshot_state_source
    if [[ -z "$requested" ]]; then
        requested="$(latest_snapshot)" || die "没有可用快照。"
    fi
    [[ "$requested" =~ ^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{6}$ ]] ||
        die "快照名称格式无效。"
    selected="$SNAPSHOT_ROOT/$requested"
    [[ -d "$selected" && ! -L "$selected" ]] || die "指定快照不存在。"
    snapshot_validate "$selected" || die "指定快照不完整或已损坏，未恢复任何文件。"

    if [[ -f "$APPLIED_STATE" && ! -L "$APPLIED_STATE" ]] && ! cmp -s -- "$STATE_FILE" "$APPLIED_STATE"; then
        draft_file="$SNAPSHOT_ROOT/unpublished-state-$(snapshot_id_new).json"
        cp -- "$STATE_FILE" "$draft_file" || die "无法保存未发布草稿；回滚已中止。"
        chmod 600 "$draft_file"
        say "检测到未发布修改；草稿已保存到 $draft_file"
    fi

    local credential_labels keep_current
    credential_labels="$(credential_diff_labels "$APPLIED_STATE" "$selected/applied-state.json" 2>/dev/null || true)"
    if [[ -n "$credential_labels" ]]; then
        credential_labels="${credential_labels//$'\n'/、}"
        say "注意：回滚会恢复旧凭据：${credential_labels}"
        if [[ ! -t 0 ]]; then
            die "当前凭据与目标快照不同；非交互模式拒绝回滚。"
        fi
        read -r -p "是否保留当前凭据并仅恢复旧配置、重新生成？[y/N] " keep_current || return 0
        if [[ "${keep_current,,}" == "y" || "${keep_current,,}" == "yes" ]]; then
            if rollback_keep_credentials "$selected"; then
                ok "已保留当前凭据并恢复旧配置，服务检查通过。"
                return 0
            fi
            warn "无法自动保留当前凭据（通常是 Hysteria2 SNI 不同或发布失败）；继续回滚将使用旧凭据。"
        fi
        read -r -p "仍使用目标快照中的旧凭据回滚？[y/N] " keep_current || return 0
        [[ "${keep_current,,}" == "y" || "${keep_current,,}" == "yes" ]] || die "已取消回滚。"
    fi

    txn="$(mktemp -d /var/backups/sb/.txn.XXXXXXXX)"
    chmod 700 "$txn"
    safe_id="rollback-$(snapshot_id_new)"
    safe_snapshot="$txn/current"
    local have_safe=0
    snapshot_state_source="$STATE_FILE"
    if [[ -f "$APPLIED_STATE" && ! -L "$APPLIED_STATE" ]]; then
        snapshot_state_source="$APPLIED_STATE"
    fi
    if create_snapshot "$safe_snapshot" "$safe_id" "$snapshot_state_source"; then
        have_safe=1
    else
        rm -rf -- "$safe_snapshot"
        warn "当前 state/服务文件不完整，无法创建回滚前安全快照；将直接恢复目标快照。"
    fi

    if restore_and_verify "$selected"; then
        rm -rf -- "$txn"
        ok "已恢复到快照 $requested，服务、配置和订阅均通过检查。"
        return 0
    fi
    warn "目标快照恢复后检查失败，正在恢复回滚前的当前版本..."
    if [[ "$have_safe" == "1" ]] && restore_and_verify "$safe_snapshot"; then
        rm -rf -- "$txn"
        die "回滚失败；已安全恢复回滚前版本。目标快照可能与该主机环境不兼容。"
    fi
    if [[ "$have_safe" == "1" ]]; then
        die "回滚和恢复当前版本均未通过检查；请立即运行 sb doctor，安全快照仍保留在 $safe_snapshot。"
    fi
    rm -rf -- "$txn"
    die "目标快照恢复后检查失败，且不存在可用的回滚前安全快照；请立即运行 sb doctor。"
}

service_state() {
    local service="$1"
    if systemctl is-active --quiet "$service" 2>/dev/null; then
        printf 'active\n'
    else
        systemctl is-active "$service" 2>/dev/null || true
    fi
}

cmd_status() {
    [[ $# -eq 0 ]] || die "用法：sb status"
    require_runtime
    require_state
    local sing_state caddy_state state_sum
    sing_state="$(service_state sing-box)"
    caddy_state="$(service_state caddy)"
    if [[ -f "$APPLIED_STATE" ]] && cmp -s -- "$STATE_FILE" "$APPLIED_STATE"; then
        state_sum="state.json 与 applied-state.json 一致"
    elif [[ -f "$APPLIED_STATE" ]]; then
        state_sum="存在尚未发布的修改（state 与 applied-state 不同）"
    else
        state_sum="尚无成功发布版本；请重新运行 install"
    fi
    say "SB ${SB_VERSION} / sing-box ${SING_BOX_VERSION}"
    say "sing-box 服务：${sing_state:-unknown}"
    say "Caddy 服务：${caddy_state:-unknown}"
    say "状态：${state_sum}"
    say "公网 IPv4：$(jq -r '.public_ip' "$STATE_FILE")"
    local fp
    fp="$(jq -r '.reality.fingerprint' "$STATE_FILE")"
    say "Reality：$(jq -r '.reality.target' "$STATE_FILE"):443 / 监听 TCP $(jq -r '.reality.listen_port' "$STATE_FILE") / 指纹 ${fp}"
    say "Hysteria2：$(jq -r '.hysteria2.sni' "$STATE_FILE") / 监听 UDP $(jq -r '.hysteria2.listen_port' "$STATE_FILE") / 证书待轮换 $(jq -r '.hysteria2.cert_pending' "$STATE_FILE")"
    say "订阅：HTTP TCP $(jq -r '.subscription.port' "$STATE_FILE") / 默认模式 $(jq -r '.default_mode' "$STATE_FILE")"
    local fp_note
    fp_note="$(fingerprint_advisory "$fp" || true)"
    [[ -n "$fp_note" ]] && say "$fp_note"
    if [[ -d "$SNAPSHOT_ROOT" ]]; then
        local -a snapshots=()
        local item
        shopt -s nullglob
        for item in "$SNAPSHOT_ROOT"/*; do
            [[ -d "$item" && -f "$item/manifest.json" ]] && snapshots+=("$item")
        done
        shopt -u nullglob
        say "可用快照：${#snapshots[@]} 个"
    fi
}

cmd_restart() {
    [[ $# -eq 0 ]] || die "用法：sb restart"
    require_runtime
    [[ -x "$SING_BOX_BIN" ]] || die "缺少 /usr/local/bin/sing-box；请重新运行 install。"
    [[ -f "$SERVER_CONFIG" && ! -L "$SERVER_CONFIG" ]] || die "缺少服务端配置；未重启 sing-box。"
    "$SING_BOX_BIN" check -c "$SERVER_CONFIG" >/dev/null 2>&1 ||
        die "服务端配置校验失败；未重启 sing-box。"
    systemctl restart sing-box.service || die "重启 sing-box 失败。"
    wait_service_active sing-box.service || die "sing-box 重启后未运行。"
    ok "sing-box 已重启。"
}

cmd_links() {
    [[ $# -eq 0 ]] || die "用法：sb links"
    require_state
    require_applied
    if ! cmp -s -- "$STATE_FILE" "$APPLIED_STATE"; then
        warn "state.json 有未发布修改；以下链接按已发布版本显示。"
    fi
    local public_ip port token
    public_ip="$(jq -r '.public_ip' "$APPLIED_STATE")"
    port="$(jq -r '.subscription.port' "$APPLIED_STATE")"
    token="$(jq -r '.subscription.token' "$APPLIED_STATE")"
    say "SFA / SFW  sing-box.json：    http://${public_ip}:${port}/${token}/sing-box.json"
    say "FlClash         mihomo.yaml： http://${public_ip}:${port}/${token}/mihomo.yaml"
    say "Shadowrocket    shadowrocket.txt：http://${public_ip}:${port}/${token}/shadowrocket.txt"
    unset token
}

cmd_target_test() {
    local -a hosts=()
    local host json_out exit_ok=0
    if [[ $# -eq 0 ]]; then
        hosts=("${TARGET_CANDIDATES[@]}")
    else
        for host in "$@"; do
            validate_hostname "$host" || die "目标站不是合法主机名：$host"
            hosts+=("${host,,}")
        done
    fi
    say "从当前 VPS 本机执行 IPv4 TCP+TLS1.3+H2 探测（每站 ${SB_TARGET_PROBES:-3} 次，按成功率与中位握手延迟排序）..."
    json_out="$(probe_reality_targets "${hosts[@]}")" || die "目标站探测失败。"
    if python3 - "$json_out" "${#hosts[@]}" <<'PY'; then
import json
import sys

results = json.loads(sys.argv[1])
single_mode = int(sys.argv[2]) == 1
full_pass = 0
any_pass = 0
for item in results:
    host = item["host"]
    ok = item["ok"]
    total = item["total"]
    if ok == total:
        full_pass += 1
        any_pass += 1
        print(f"  [PASS] {host:<26} {ok}/{total}  中位 {item['median_ms']:.1f} ms（{item['min_ms']:.1f}–{item['max_ms']:.1f} ms）")
    elif ok > 0:
        any_pass += 1
        err = f" | {item['error']}" if item["error"] else ""
        print(f"  [WARN] {host:<26} {ok}/{total}  中位 {item['median_ms']:.1f} ms（不稳定）{err}")
    else:
        err = f" | {item['error']}" if item["error"] else ""
        print(f"  [FAIL] {host:<26} {ok}/{total}  不满足 TLS 1.3 + ALPN h2 或连接失败{err}")
if single_mode:
    raise SystemExit(0 if full_pass == 1 else 1)
raise SystemExit(0 if any_pass > 0 else 1)
PY
        exit_ok=1
    else
        exit_ok=0
    fi
    say "说明：上述仅为 VPS 到目标站的握手延迟，不代表国内到 VPS 路径；冷门域名也不保证绝对安全，建议保留 2–3 个备选域名。"
    [[ "$exit_ok" == "1" ]]
}

cmd_creds() {
    [[ $# -eq 0 ]] || die "用法：sb creds"
    require_state
    say "以下内容属于访问凭据；不会写入普通日志。请在可信终端查看。"
    say "Reality UUID：$(jq -r '.reality.uuid' "$STATE_FILE")"
    say "Reality short_id：$(jq -r '.reality.short_id' "$STATE_FILE")"
    say "Reality private_key：$(jq -r '.reality.private_key' "$STATE_FILE")"
    say "Hysteria2 password：$(jq -r '.hysteria2.password' "$STATE_FILE")"
    say "Subscription token：$(jq -r '.subscription.token' "$STATE_FILE")"
}

server_config_redacted() {
    require_state
    [[ -f "$SERVER_CONFIG" ]] || die "服务端配置不存在；请先执行 install 或 apply。"
    jq '
      (.inbounds[]? | select(.type == "vless") | .users[]?.uuid) = "<redacted>" |
      (.inbounds[]? | select(.type == "vless") | .tls.reality.private_key) = "<redacted>" |
      (.inbounds[]? | select(.type == "vless") | .tls.reality.short_id) = ["<redacted>"] |
      (.inbounds[]? | select(.type == "hysteria2") | .users[]?.password) = "<redacted>"
    ' "$SERVER_CONFIG"
}

cmd_client_show() {
    [[ $# -eq 0 ]] || die "用法：sb client show"
    require_state
    local state_file="$STATE_FILE"
    say "Public IP：$(jq -r '.public_ip' "$state_file")"
    say "Reality target：$(jq -r '.reality.target' "$state_file")"
    say "Reality port：$(jq -r '.reality.listen_port' "$state_file")"
    local fp fp_note
    fp="$(jq -r '.reality.fingerprint' "$state_file")"
    say "Reality uTLS fingerprint：${fp}"
    fp_note="$(fingerprint_advisory "$fp" || true)"
    [[ -n "$fp_note" ]] && say "$fp_note"
    say "Hysteria2 port：$(jq -r '.hysteria2.listen_port' "$state_file")"
    say "Hysteria2 SNI：$(jq -r '.hysteria2.sni' "$state_file")"
    say "Subscription port：$(jq -r '.subscription.port' "$state_file")"
    say "Default mode：$(jq -r '.default_mode' "$state_file")"
    say "Hysteria2 certificate pin 已配置（值不在普通状态输出中显示）"
    say "UUID、密码和 token 请使用 sudo sb creds 明确查看；SFA/FlClash 默认为 Auto（Reality + Hysteria2 测速切换），Shadowrocket 仅含 Reality。"
}

state_set_key() {
    local key="$1" value="$2" value_file temporary old_value
    value_file="$(make_tmp)/value"
    printf '%s' "$value" > "$value_file"
    chmod 600 "$value_file"
    temporary="$(mktemp "$STATE_DIR/.state.XXXXXXXX")"
    case "$key" in
        target)
            jq --rawfile value "$value_file" '.reality.target = $value' "$STATE_FILE" > "$temporary"
            ;;
        hy2-sni)
            old_value="$(jq -r '.hysteria2.sni' "$STATE_FILE")"
            if [[ "$old_value" == "$value" ]]; then
                jq '.hysteria2.sni = .hysteria2.sni' "$STATE_FILE" > "$temporary"
            else
                jq --rawfile value "$value_file" \
                    '.hysteria2.sni = $value | .hysteria2.cert_pending = true' \
                    "$STATE_FILE" > "$temporary"
            fi
            ;;
        fingerprint)
            jq --rawfile value "$value_file" '.reality.fingerprint = $value' "$STATE_FILE" > "$temporary"
            ;;
        reality-port)
            jq --argjson value "$value" '.reality.listen_port = $value' "$STATE_FILE" > "$temporary"
            ;;
        hy2-port)
            jq --argjson value "$value" '.hysteria2.listen_port = $value' "$STATE_FILE" > "$temporary"
            ;;
        subscription-port)
            jq --argjson value "$value" '.subscription.port = $value' "$STATE_FILE" > "$temporary"
            ;;
        public-ip)
            jq --rawfile value "$value_file" '.public_ip = $value' "$STATE_FILE" > "$temporary"
            ;;
        default-mode)
            jq --rawfile value "$value_file" '.default_mode = $value' "$STATE_FILE" > "$temporary"
            ;;
        *)
            rm -f -- "$temporary" "$value_file"
            return 1
            ;;
    esac
    chmod 600 "$temporary"
    validate_state_file "$temporary"
    mv -f -- "$temporary" "$STATE_FILE"
    unset value
}

state_set_credential() {
    local jq_filter="$1" value="$2" value_file temporary
    value_file="$(make_tmp)/secret-value"
    printf '%s' "$value" > "$value_file"
    chmod 600 "$value_file"
    temporary="$(mktemp "$STATE_DIR/.state.XXXXXXXX")"
    jq --rawfile value "$value_file" "$jq_filter" "$STATE_FILE" > "$temporary"
    chmod 600 "$temporary"
    validate_state_file "$temporary"
    mv -f -- "$temporary" "$STATE_FILE"
    unset value
}

cmd_client_set() {
    require_runtime
    require_state
    local no_apply=0
    if [[ $# -ge 1 && "${!#}" == "--no-apply" ]]; then
        no_apply=1
        set -- "${@:1:$(($# - 1))}"
    fi
    [[ $# -eq 2 ]] || die "用法：sb client set <key> <value> [--no-apply]"
    local key="$1" value="$2" reality_port hy2_port sub_port
    if [[ "$no_apply" != "1" ]]; then
        require_applied
    fi
    case "$key" in
        target)
            value="${value,,}"
            validate_hostname "$value" || die "target 必须是合法主机名。"
            if [[ "${SB_FORCE:-0}" != "1" ]] && ! target_supports_reality "$value"; then
                die "目标站未通过 TLS 1.3 + ALPN h2 测试；state 未修改。"
            fi
            ;;
        hy2-sni)
            value="${value,,}"
            validate_hostname "$value" || die "hy2-sni 必须是合法主机名。"
            ;;
        fingerprint)
            value="${value,,}"
            validate_fingerprint "$value" || die "不支持的 uTLS fingerprint。"
            ;;
        reality-port|hy2-port|subscription-port)
            validate_port "$value" || die "端口必须是 1..65535 的整数。"
            value=$((10#$value))
            reality_port="$(jq -r '.reality.listen_port' "$STATE_FILE")"
            hy2_port="$(jq -r '.hysteria2.listen_port' "$STATE_FILE")"
            sub_port="$(jq -r '.subscription.port' "$STATE_FILE")"
            case "$key" in
                reality-port) reality_port="$value" ;;
                hy2-port) hy2_port="$value" ;;
                subscription-port) sub_port="$value" ;;
            esac
            [[ "$reality_port" != "$hy2_port" && "$reality_port" != "$sub_port" && "$hy2_port" != "$sub_port" ]] ||
                die "Reality、Hysteria2 和订阅端口必须互不相同。"
            ;;
        public-ip)
            validate_global_ipv4 "$value" || die "public-ip 必须是公网 IPv4 地址。"
            ;;
        default-mode)
            value="${value,,}"
            case "$value" in
                rule) value="Rule" ;;
                global) value="Global" ;;
                direct) value="Direct" ;;
                *) die "default-mode 必须为 Rule、Global 或 Direct。" ;;
            esac
            ;;
        *)
            die "不支持的 key。支持：target、hy2-sni、fingerprint、reality-port、hy2-port、subscription-port、public-ip、default-mode。"
            ;;
    esac
    state_set_key "$key" "$value"
    ok "已更新 state：$key。"
    if [[ "$key" == "hy2-sni" ]]; then
        say "Hy2 SNI 变更已标记 cert_pending；下一次发布才会生成并使用新证书。"
    elif [[ "$key" == "fingerprint" ]]; then
        local fp_note
        fp_note="$(fingerprint_advisory "$value" || true)"
        [[ -n "$fp_note" ]] && say "$fp_note"
    fi
    if [[ "$no_apply" == "1" ]]; then
        say "未发布；运行 sudo sb apply 使修改生效。"
        return 0
    fi
    perform_apply 0
}

# The jq filter arguments intentionally contain literal jq variable references.
# shellcheck disable=SC2016
cmd_client_rotate() {
    require_runtime
    require_state
    local no_apply=0
    if [[ $# -ge 1 && "${!#}" == "--no-apply" ]]; then
        no_apply=1
        set -- "${@:1:$(($# - 1))}"
    fi
    [[ $# -eq 1 ]] || die "用法：sb client rotate <uuid|hy2-password|token|cert> [--no-apply]"
    local kind="$1" value temporary
    if [[ "$no_apply" != "1" ]]; then
        require_applied
    fi
    case "$kind" in
        uuid)
            value="$("$SING_BOX_BIN" generate uuid)"
            [[ "$value" =~ ^[0-9a-fA-F-]{36}$ ]] || die "生成 UUID 失败。"
            state_set_credential '.reality.uuid = $value' "$value"
            ;;
        hy2-password)
            value="$(openssl rand -base64 32 | tr -d '\r\n')"
            [[ ${#value} -ge 32 ]] || die "生成 Hysteria2 密码失败。"
            state_set_credential '.hysteria2.password = $value' "$value"
            ;;
        token)
            value="$(openssl rand -hex 24)"
            [[ "$value" =~ ^[0-9a-f]{48}$ ]] || die "生成订阅 token 失败。"
            state_set_credential '.subscription.token = $value' "$value"
            ;;
        cert)
            temporary="$(mktemp "$STATE_DIR/.state.XXXXXXXX")"
            jq '.hysteria2.cert_pending = true' "$STATE_FILE" > "$temporary"
            chmod 600 "$temporary"
            validate_state_file "$temporary"
            mv -f -- "$temporary" "$STATE_FILE"
            ;;
        *)
            die "不支持的轮换类型。"
            ;;
    esac
    unset value
    ok "已更新 state 中的轮换请求：$kind。"
    if [[ "$kind" == "cert" || "$kind" == "token" ]]; then
        if [[ "$kind" == "cert" ]]; then
            say "新证书只在下一次发布时生成；未发布前当前证书继续服务。"
        else
            say "未发布前旧 token 目录仍可访问；apply 成功后旧链接失效。"
        fi
    fi
    if [[ "$no_apply" == "1" ]]; then
        say "未发布；运行 sudo sb apply 使修改生效。"
        return 0
    fi
    perform_apply 0
}

cmd_logs() {
    [[ $# -ge 1 && $# -le 2 ]] || die "用法：sb logs <sing-box|caddy> [行数]"
    require_runtime
    local service_name="$1" lines="${2:-100}" unit
    case "$service_name" in
        sing-box) unit="sing-box.service" ;;
        caddy) unit="caddy.service" ;;
        *) die "日志类型必须为 sing-box 或 caddy。" ;;
    esac
    if [[ ! "$lines" =~ ^[0-9]{1,5}$ ]] || (( 10#$lines < 1 || 10#$lines > 10000 )); then
        die "行数必须为 1..10000。"
    fi
    journalctl -u "$unit" -n "$((10#$lines))" --no-pager -o short-iso
}

DOCTOR_FAILURES=0
doctor_pass() { ok "$*"; }
doctor_fail() { doctor_pass_fail "$*"; }
doctor_pass_fail() {
    printf '[FAIL] %s\n' "$*" >&2
    DOCTOR_FAILURES=$((DOCTOR_FAILURES + 1))
}
doctor_warn() { warn "$*"; }

cmd_doctor() {
    [[ $# -eq 0 ]] || die "用法：sb doctor"
    require_runtime
    DOCTOR_FAILURES=0
    if [[ -f "$STATE_FILE" ]]; then
        doctor_pass "state.json 存在"
        if validate_state_file "$STATE_FILE" >/dev/null 2>&1; then doctor_pass "state.json 结构有效"; else doctor_fail "state.json 结构无效"; fi
        if [[ "$(stat -c '%a:%u:%g' "$STATE_FILE" 2>/dev/null)" == "600:0:0" ]]; then doctor_pass "state.json 为 root:root 600"; else doctor_fail "state.json 不是 root:root 600"; fi
    else
        doctor_fail "缺少 /etc/sb/state.json"
        return 1
    fi
    if [[ -x "$SING_BOX_BIN" ]] && "$SING_BOX_BIN" version 2>/dev/null | grep -Fq "version ${SING_BOX_VERSION}"; then
        doctor_pass "sing-box 版本为 ${SING_BOX_VERSION}"
    else
        doctor_fail "sing-box 版本不是 ${SING_BOX_VERSION} 或无法执行"
    fi
    if [[ -f "$APPLIED_STATE" ]]; then
        if validate_state_file "$APPLIED_STATE" >/dev/null 2>&1; then doctor_pass "applied-state.json 有效"; else doctor_fail "applied-state.json 无效"; fi
        if [[ "$(stat -c '%a:%u:%g' "$APPLIED_STATE" 2>/dev/null)" == "600:0:0" ]]; then doctor_pass "applied-state.json 权限正确"; else doctor_fail "applied-state.json 权限错误"; fi
    else
        doctor_fail "缺少成功发布的 applied-state.json"
    fi
    if [[ -f "$SERVER_CONFIG" && -x "$SING_BOX_BIN" ]] && "$SING_BOX_BIN" check -c "$SERVER_CONFIG" >/dev/null 2>&1; then
        doctor_pass "服务端配置通过 sing-box check"
        if python3 - "$SERVER_CONFIG" >/dev/null 2>&1 <<'PY'; then
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
inbounds = cfg.get("inbounds", [])
assert inbounds
assert all(ib.get("listen") == "0.0.0.0" for ib in inbounds)
assert all("multiplex" not in ib for ib in inbounds)
assert cfg.get("dns", {}).get("strategy") == "ipv4_only"
PY
            doctor_pass "服务端配置保持纯 IPv4（0.0.0.0 / ipv4_only）且未启用 multiplex"
        else
            doctor_fail "服务端配置未保持纯 IPv4 或意外启用了 multiplex"
        fi
    else
        doctor_fail "服务端配置无法通过 sing-box check"
    fi
    if [[ -f "$CADDYFILE" ]] && caddy validate --config "$CADDYFILE" --adapter caddyfile >/dev/null 2>&1; then
        doctor_pass "Caddyfile 校验通过"
    else
        doctor_fail "Caddyfile 校验失败"
    fi
    if systemctl is-active --quiet sing-box.service; then doctor_pass "sing-box.service active"; else doctor_fail "sing-box.service 非 active"; fi
    if systemctl is-active --quiet caddy.service; then doctor_pass "caddy.service active"; else doctor_fail "caddy.service 非 active"; fi

    local tmp cert_meta
    tmp="$(make_tmp)"
    if [[ -f "$APPLIED_STATE" ]]; then
        if check_subscriptions_http "$APPLIED_STATE"; then
            if grep -q 'handle_path /rules/' "$CADDYFILE" 2>/dev/null; then
                doctor_pass "三条已发布订阅和 2 个规则集经本地 HTTP 返回 200"
            else
                doctor_pass "三条已发布订阅经本地 HTTP 返回 200"
            fi
        else
            doctor_fail "已发布订阅或托管规则集的本地 HTTP 检查失败"
        fi
        if grep -q 'handle_path /rules/' "$CADDYFILE" 2>/dev/null; then
            if rule_sets_ready; then
                doctor_pass "2 个客户端规则集已由 VPS 托管"
                local now_ts file_ts age_days rtag
                now_ts="$(date +%s)"
                for rtag in "${RULE_SET_TAGS[@]}"; do
                    file_ts="$(stat -c '%Y' "$RULES_DIR/$rtag.srs" 2>/dev/null || echo "$now_ts")"
                    age_days=$(( (now_ts - file_ts) / 86400 ))
                    if (( age_days >= 7 )); then
                        doctor_warn "规则集 ${rtag}.srs 已 ${age_days} 天未更新；请检查 sb-rules.timer 与 journalctl -u sb-rules.service"
                    fi
                done
            else
                doctor_fail "客户端规则集缺失或损坏"
            fi
            if systemctl is-active --quiet sb-rules.timer; then doctor_pass "规则集自动更新 timer active"; else doctor_warn "规则集自动更新 timer 未启用"; fi
        fi
        cp -- "$APPLIED_STATE" "$tmp/state.json"
        if render_state "$tmp/state.json" "$tmp/render" >/dev/null 2>&1; then
            if cmp -s -- "$tmp/render/config.json" "$SERVER_CONFIG" &&
                [[ -f "$CADDYFILE" ]] && cmp -s -- "$tmp/render/Caddyfile" "$CADDYFILE"; then
                doctor_pass "已发布服务端配置与 applied-state 渲染结果一致"
            else
                doctor_fail "服务端配置/Caddyfile 与 applied-state 渲染结果不一致"
            fi
        else
            doctor_fail "无法从 applied-state 渲染配置"
        fi
    fi
    if cmp -s -- "$STATE_FILE" "$APPLIED_STATE" 2>/dev/null; then
        doctor_pass "state 与 applied-state 一致"
    else
        doctor_warn "state 与 applied-state 不同；存在待发布修改"
    fi
    if [[ -s "$HY2_CERT" && -s "$HY2_KEY" ]]; then
        cert_meta="$tmp/cert-meta.json"
        if certificate_metadata "$HY2_CERT" "$cert_meta" >/dev/null 2>&1; then
            if [[ "$(jq -r '.hysteria2.cert_pending' "$STATE_FILE")" == "true" ]]; then
                doctor_warn "Hysteria2 证书待轮换"
            elif jq -e --slurpfile meta "$cert_meta" \
                '.hysteria2.cert_sha256 == $meta[0].cert_sha256 and .hysteria2.cert_public_key_sha256 == $meta[0].cert_public_key_sha256' \
                "$STATE_FILE" >/dev/null; then
                doctor_pass "Hysteria2 证书与 state 固定值一致"
            else
                doctor_fail "Hysteria2 证书与 state 固定值不一致"
            fi
        else
            doctor_fail "无法读取 Hysteria2 证书"
        fi
        if [[ "$(stat -c '%a:%u:%g' "$HY2_CERT" 2>/dev/null)" == "600:0:0" &&
            "$(stat -c '%a:%u:%g' "$HY2_KEY" 2>/dev/null)" == "600:0:0" ]]; then
            doctor_pass "Hysteria2 证书与私钥权限正确"
        else
            doctor_fail "Hysteria2 证书或私钥权限错误"
        fi
    else
        doctor_fail "缺少 Hysteria2 证书或私钥"
    fi

    local value
    value="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)"
    if [[ "$value" == "bbr" ]]; then doctor_pass "BBR 已启用"; else doctor_fail "BBR 未启用"; fi
    value="$(sysctl -n net.core.default_qdisc 2>/dev/null || true)"
    if [[ "$value" == "fq" ]]; then doctor_pass "default_qdisc=fq"; else doctor_fail "default_qdisc 不是 fq"; fi
    if [[ "$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || true)" == "1" &&
        "$(sysctl -n net.ipv6.conf.default.disable_ipv6 2>/dev/null || true)" == "1" &&
        "$(sysctl -n net.ipv6.conf.lo.disable_ipv6 2>/dev/null || true)" == "1" ]]; then
        doctor_pass "IPv6 已在 all/default/lo 禁用"
    else
        doctor_fail "IPv6 禁用参数不完整"
    fi
    if command -v ufw >/dev/null 2>&1; then
        if LC_ALL=C ufw status 2>/dev/null | grep -q 'Status: inactive'; then
            doctor_pass "UFW 已关闭（端口由 AWS 安全组管理）"
        else
            doctor_fail "UFW 当前不是 inactive；apply/install 会自动关闭"
        fi
    else
        doctor_pass "UFW 未安装（端口由 AWS 安全组管理）"
    fi
    local reality_port hy2_port subscription_port live_state_file
    if [[ -f "$APPLIED_STATE" ]]; then
        live_state_file="$APPLIED_STATE"
    else
        live_state_file="$STATE_FILE"
    fi
    reality_port="$(jq -r '.reality.listen_port' "$live_state_file")"
    hy2_port="$(jq -r '.hysteria2.listen_port' "$live_state_file")"
    subscription_port="$(jq -r '.subscription.port' "$live_state_file")"
    if ss -H -ltn "sport = :${reality_port}" | grep -q .; then doctor_pass "Reality TCP 端口正在监听"; else doctor_fail "Reality TCP 端口未监听"; fi
    if ss -H -lun "sport = :${hy2_port}" | grep -q .; then doctor_pass "Hysteria2 UDP 端口正在监听"; else doctor_fail "Hysteria2 UDP 端口未监听"; fi
    if ss -H -ltn "sport = :${subscription_port}" | grep -q .; then doctor_pass "订阅 HTTP 端口正在监听"; else doctor_fail "订阅 HTTP 端口未监听"; fi
    local live_target live_fp live_fp_note probe_json probe_line
    live_target="$(jq -r '.reality.target' "$live_state_file")"
    live_fp="$(jq -r '.reality.fingerprint' "$live_state_file")"
    if target_supports_reality "$live_target"; then
        doctor_pass "Reality 目标站支持 TLS 1.3 + ALPN h2"
        probe_json="$(probe_reality_targets "$live_target" 2>/dev/null || true)"
        if [[ -n "$probe_json" ]]; then
            probe_line="$(python3 - "$probe_json" <<'PY' 2>/dev/null || true
import json, sys
data = json.loads(sys.argv[1])[0]
if data["ok"] == data["total"]:
    print(f"PASS|{data['ok']}/{data['total']} 中位 {data['median_ms']:.1f} ms（{data['min_ms']:.1f}–{data['max_ms']:.1f} ms）")
elif data["ok"] > 0:
    print(f"WARN|{data['ok']}/{data['total']} 中位 {data['median_ms']:.1f} ms（存在波动）")
else:
    print(f"WARN|0/{data['total']} 探测失败：{data['error']}")
PY
)"
            case "$probe_line" in
                PASS\|*) doctor_pass "Reality 目标站连续探测：${probe_line#PASS|}" ;;
                WARN\|*) doctor_warn "Reality 目标站连续探测：${probe_line#WARN|}" ;;
            esac
        fi
    else
        doctor_fail "Reality 目标站当前未通过 TLS 1.3 + ALPN h2 测试"
    fi
    live_fp_note="$(fingerprint_advisory "$live_fp" || true)"
    case "$live_fp" in
        random|randomized|randomizednoalpn)
            doctor_warn "uTLS 指纹 ${live_fp}：${live_fp_note#注意：}"
            ;;
        *)
            [[ -n "$live_fp_note" ]] && say "[INFO] 当前 uTLS 指纹 ${live_fp}（${live_fp_note#提示：}）"
            ;;
    esac
    if (( DOCTOR_FAILURES > 0 )); then
        say "诊断完成：${DOCTOR_FAILURES} 项失败。"
        return 1
    fi
    say "诊断完成：未发现失败项。"
}

cmd_rules() {
    [[ $# -eq 1 ]] || die "用法：sb rules refresh"
    [[ "$1" == "refresh" ]] || die "用法：sb rules refresh"
    require_runtime
    [[ -x "$SING_BOX_BIN" ]] || die "缺少 /usr/local/bin/sing-box；请重新运行 install。"
    refresh_rule_sets
}

cmd_uninstall() {
    local assume_yes=0 caddy_original=false sing_box_original=false restore_caddy=false
    local manifest="$ORIGINAL_BACKUP/original-manifest.json"
    case "${1:-}" in
        --yes)
            [[ $# -eq 1 ]] || die "用法：sb uninstall [--yes]"
            assume_yes=1
            ;;
        "")
            ;;
        *)
            die "用法：sb uninstall [--yes]"
            ;;
    esac
    [[ "$EUID" -eq 0 ]] || die "请使用 sudo 运行卸载。"

    [[ -f "$STATE_FILE" && ! -L "$STATE_FILE" ]] ||
        die "未发现有效 /etc/sb/state.json；拒绝卸载。"
    validate_state_file "$STATE_FILE" || die "state.json 校验失败；拒绝卸载。"
    require_private_file "$STATE_FILE" 600
    [[ -d "$ORIGINAL_BACKUP" && ! -L "$ORIGINAL_BACKUP" ]] ||
        die "原始配置备份目录缺失或不是普通目录；拒绝卸载。"
    [[ -f "$manifest" && ! -L "$manifest" ]] ||
        die "安装前备份清单缺失；拒绝卸载。"
    jq -e '(.schema == 1) and ((.caddyfile_present | type) == "boolean") and ((.sing_box_path_present | type) == "boolean")' "$manifest" >/dev/null ||
        die "安装前备份清单不完整或格式错误；拒绝卸载。"
    caddy_original="$(jq -r '.caddyfile_present' "$manifest")" ||
        die "无法读取安装前备份清单。"
    sing_box_original="$(jq -r '.sing_box_path_present' "$manifest")" ||
        die "无法读取安装前备份清单。"
    if [[ "$caddy_original" == "true" ]]; then
        [[ -f "$ORIGINAL_BACKUP/Caddyfile" && ! -L "$ORIGINAL_BACKUP/Caddyfile" ]] ||
            die "原始 Caddyfile 备份缺失或不是普通文件，卸载中止。"
        restore_caddy=true
    fi
    if [[ "$sing_box_original" == "true" ]]; then
        [[ -d "$ORIGINAL_BACKUP/sing-box" && ! -L "$ORIGINAL_BACKUP/sing-box" ]] ||
            die "原始 /etc/sing-box 备份缺失或不是普通目录，卸载中止。"
    fi

    if [[ "$assume_yes" != "1" ]]; then
        say "即将删除 SB 服务、配置、订阅和规则集。"
        say "安装前存在 Caddyfile 或 /etc/sing-box 时，会恢复备份。"
        say "不会卸载 apt 软件包，不会删除 UFW 规则，也不会恢复 sysctl/时区设置。"
        local confirmation
        read -r -p "输入 yes 确认卸载: " confirmation || die "已取消。"
        [[ "$confirmation" == "yes" ]] || die "已取消。"
    fi

    systemctl disable --now sb-rules.timer 2>/dev/null || true
    systemctl stop sb-rules.service 2>/dev/null || true
    systemctl disable --now sing-box.service 2>/dev/null || true
    systemctl disable --now caddy.service 2>/dev/null || true

    rm -f -- "$RULES_SERVICE" "$RULES_TIMER" "$SING_BOX_SERVICE"

    if [[ "$sing_box_original" == "true" ]]; then
        rm -rf -- "$SERVER_CONFIG_DIR"
        cp -a -- "$ORIGINAL_BACKUP/sing-box" "$SERVER_CONFIG_DIR" ||
            die "恢复 /etc/sing-box 备份失败。"
    else
        rm -rf -- "$SERVER_CONFIG_DIR"
    fi

    if [[ "$caddy_original" == "true" ]]; then
        cp -a -- "$ORIGINAL_BACKUP/Caddyfile" "$CADDYFILE" ||
            die "恢复 Caddyfile 备份失败。"
    else
        rm -f -- "$CADDYFILE"
    fi

    rm -f -- "$SELF_PATH" "$SING_BOX_BIN"
    rm -rf -- "$STATE_DIR" "$SB_LIB_DIR" "$SNAPSHOT_ROOT"
    systemctl daemon-reload 2>/dev/null || true

    if [[ "$restore_caddy" == "true" ]]; then
        systemctl enable --now caddy.service >/dev/null 2>&1 ||
            warn "原始 Caddyfile 已恢复，但 Caddy 启动失败，请检查。"
    fi

    ok "SB 已卸载。"
    say "apt 软件包、UFW 规则、sysctl/时区设置未清理；Caddy 软件包仍保留。"
    if [[ "$sing_box_original" == "true" ]]; then
        say "已恢复 /etc/sing-box 原配置；原 sing-box systemd 服务未备份，需要时请自行恢复。"
    fi
}

cmd_sync() {
    [[ $# -eq 0 ]] || die "用法：sb sync"
    require_runtime
    require_state
    local tmp primary fallback
    tmp="$(make_tmp)/sb.sh"
    primary="${SB_SCRIPT_UPDATE_URL:-$SB_SCRIPT_UPDATE_URL_DEFAULT}"
    fallback="${SB_SCRIPT_UPDATE_FALLBACK_URL:-$SB_SCRIPT_UPDATE_FALLBACK_DEFAULT}"
    if ! curl -fsSL --connect-timeout 10 --max-time 60 --retry 2 --retry-delay 1 --retry-all-errors \
        -o "$tmp" "$primary" 2>/dev/null; then
        curl -fsSL --connect-timeout 10 --max-time 60 --retry 2 --retry-delay 1 --retry-all-errors \
            -o "$tmp" "$fallback" 2>/dev/null ||
            die "无法下载最新 sb.sh；当前脚本和订阅未变更。"
    fi
    if [[ ! -s "$tmp" ]] || ! bash -n "$tmp"; then
        die "下载到的 sb.sh 无效；当前脚本和订阅未变更。"
    fi
    if ! grep -q 'SB - self-contained sing-box deployment manager for Ubuntu 24.04 LTS' "$tmp"; then
        die "下载到的文件不是 SB 脚本；当前脚本和订阅未变更。"
    fi
    local new_ver
    new_ver="$(sed -n 's/^readonly SB_VERSION="\([^"]*\)".*/\1/p' "$tmp" | head -n 1 || true)"
    if [[ -n "$new_ver" ]]; then
        say "已下载最新 sb.sh（${SB_VERSION} -> ${new_ver}），开始同步原文件并重新生成订阅..."
    else
        say "已下载最新 sb.sh，开始同步原文件并重新生成订阅..."
    fi
    bash "$tmp" install ||
        die "更新失败；请运行 sb doctor 检查，必要时重新执行 sudo bash sb.sh install。"
    ok "原文件已同步，订阅已重新生成。"
}

cmd_version() {
    say "sb ${SB_VERSION}"
    say "目标 sing-box ${SING_BOX_VERSION}"
}

cmd_help() {
    cat <<'EOF'
SB - Ubuntu 24.04 单机 sing-box 一键部署工具

用法：
  sb                               打开 12 项管理菜单
  sudo bash sb.sh install          首次安装；也可安全重跑以恢复未完成安装
  sb apply                         本地重新生成客户端配置并发布
  sb rollback [快照]               恢复指定快照；省略名称时使用最新快照
  sb rollback --list               列出最近快照
  sb status                        查看服务、端口和待发布状态
  sb restart                       校验配置并重启 sing-box 服务
  sb links                         显示三条含 token 的订阅链接
  sb target test [host ...]        多轮探测并排序 Reality 目标站（延迟与成功率）
  sb creds                         明确显示 UUID、密码、token、私钥
  sb logs <sing-box|caddy> [行数]  查看 systemd 日志
  sb rules refresh                 更新分流模式（刷新规则集）
  sb sync                          从 GitHub 同步最新 sb.sh（高级自更新）
  sb doctor                        检查二进制、配置、权限、服务、端口、规则集和 HTTP
  sb uninstall [--yes]             一键卸载 SB 生成的服务、配置和订阅
  sb client show                   显示不含秘密的客户端参数
  sb client set <key> <value> [--no-apply]
  sb client rotate <uuid|hy2-password|token|cert> [--no-apply]
  sb help                          显示本帮助
  sb version                       显示版本

client set 支持：
  target  hy2-sni  fingerprint  reality-port  hy2-port
  subscription-port  public-ip  default-mode

说明：
  client set/rotate 默认修改后立即 apply；--no-apply 只改 state。
  单变量指纹切换：sb client set fingerprint <chrome|firefox|safari|edge|ios|qq>
  注意：ios/edge/qq 兼容本 sing-box 服务端，但勿照搬到 Xray 26.9.8+ 服务端。
  修改 target 会先测试 TLS 1.3 + ALPN h2；SB_FORCE=1 可跳过该测试。
  修改 hy2-sni 或 rotate cert 只标记 cert_pending；下一次发布才生成证书。
  发布前自动快照，失败自动回滚；成功快照最多保留 10 个。
  配置生成验证入口：bash sb.sh __render <state.json> <outdir>
EOF
}

menu_publish() {
    local choice snapshot
    while true; do
        say ""
        say "发布与回滚"
        say "  1) 立即 apply 并发布"
        say "  2) 列出快照"
        say "  3) 回滚到指定快照"
        say "  0) 返回"
        read -r -p "选择: " choice || return 0
        case "$choice" in
            1) run_sb_action apply || true ;;
            2) cmd_rollback_list || true ;;
            3)
                read -r -p "快照名称: " snapshot || return 0
                if [[ -n "$snapshot" ]]; then run_sb_action rollback "$snapshot" || true; fi
                ;;
            0) return 0 ;;
            *) warn "无效选择。" ;;
        esac
    done
}

menu_credentials() {
    local choice kind confirm
    while true; do
        say ""
        say "凭据与安全"
        say "  1) 查看凭据（会在当前终端明文显示）"
        say "  2) 轮换 UUID（节点凭据泄露；客户端需刷新订阅）"
        say "  3) 轮换 Hysteria2 密码"
        say "  4) 轮换订阅 token（链接外泄；不断已导入节点）"
        say "  5) 轮换 Hysteria2 证书"
        say "  0) 返回"
        read -r -p "选择: " choice || return 0
        case "$choice" in
            1) cmd_creds || true ;;
            2|3|4|5)
                case "$choice" in
                    2) kind="uuid" ;;
                    3) kind="hy2-password" ;;
                    4) kind="token" ;;
                    5) kind="cert" ;;
                esac
                read -r -p "将修改 state 并立即发布；继续？[y/N] " confirm || return 0
                if [[ "${confirm,,}" == "y" || "${confirm,,}" == "yes" ]]; then
                    run_sb_action client rotate "$kind" || true
                fi
                ;;
            0) return 0 ;;
            *) warn "无效选择。" ;;
        esac
    done
}

menu_logs() {
    local service lines
    read -r -p "服务 [sing-box/caddy]: " service || return 0
    read -r -p "行数 [100]: " lines || return 0
    if [[ -z "$lines" ]]; then lines="100"; fi
    cmd_logs "$service" "$lines" || true
}

menu_ports() {
    local choice key port confirm reality_port hy2_port sub_port
    while true; do
        say ""
        say "修改端口"
        say "  1) Reality TCP 端口：$(jq -r '.reality.listen_port' "$STATE_FILE")"
        say "  2) Hysteria2 UDP 端口：$(jq -r '.hysteria2.listen_port' "$STATE_FILE")"
        say "  3) 订阅 TCP 端口：$(jq -r '.subscription.port' "$STATE_FILE")"
        say "  0) 返回"
        say "修改后需要到 AWS/Lightsail 安全组放行新端口；脚本只会关闭 UFW，不会改云安全组。"
        read -r -p "选择: " choice || return 0
        case "$choice" in
            1|2|3)
                read -r -p "新端口: " port || return 0
                if ! validate_port "$port"; then
                    warn "端口必须是 1..65535 的整数。"
                    continue
                fi
                port=$((10#$port))
                case "$choice" in
                    1) key="reality-port" ;;
                    2) key="hy2-port" ;;
                    3) key="subscription-port" ;;
                esac
                reality_port="$(jq -r '.reality.listen_port' "$STATE_FILE")"
                hy2_port="$(jq -r '.hysteria2.listen_port' "$STATE_FILE")"
                sub_port="$(jq -r '.subscription.port' "$STATE_FILE")"
                case "$key" in
                    reality-port) reality_port="$port" ;;
                    hy2-port) hy2_port="$port" ;;
                    subscription-port) sub_port="$port" ;;
                esac
                if [[ "$reality_port" == "$hy2_port" || "$reality_port" == "$sub_port" || "$hy2_port" == "$sub_port" ]]; then
                    warn "Reality、Hysteria2 和订阅端口必须互不相同。"
                    continue
                fi
                read -r -p "确认修改并立即发布？[y/N] " confirm || return 0
                if [[ "${confirm,,}" == "y" || "${confirm,,}" == "yes" ]]; then
                    if run_sb_action client set "$key" "$port"; then
                        if [[ "$key" == "subscription-port" ]]; then
                            say "订阅端口已修改；请用菜单 3 查看新的订阅链接。"
                        else
                            say "端口已修改；请在客户端刷新订阅，并在 AWS/Lightsail 安全组放行新端口。"
                        fi
                    fi
                fi
                ;;
            0) return 0 ;;
            *) warn "无效选择。" ;;
        esac
    done
}

menu_restart_singbox() {
    local confirm
    read -r -p "重启 sing-box 会短暂中断代理；继续？[y/N] " confirm || return 0
    if [[ "${confirm,,}" == "y" || "${confirm,,}" == "yes" ]]; then
        run_sb_action restart || true
    fi
}

menu_reality_tuning() {
    local choice raw_hosts host target fp confirm fp_choice
    local -a host_list=()
    while true; do
        say ""
        say "Reality 目标站测试与指纹切换"
        say "  当前目标站：$(jq -r '.reality.target' "$STATE_FILE")"
        say "  当前指纹：  $(jq -r '.reality.fingerprint' "$STATE_FILE")"
        say "  1) 测试全部候选目标站（3 次探测，显示延迟 ms 与成功率）"
        say "  2) 测试自定义目标站（空格分隔可测多个）"
        say "  3) 切换 Reality 目标站（单变量修改并立即发布）"
        say "  4) 切换 Reality uTLS 指纹（单变量修改并立即发布）"
        say "  0) 返回"
        read -r -p "选择: " choice || return 0
        case "$choice" in
            1) cmd_target_test || true ;;
            2)
                read -r -p "输入域名（空格分隔）: " raw_hosts || return 0
                if [[ -n "$raw_hosts" ]]; then
                    read -r -a host_list <<< "$raw_hosts"
                    if [[ ${#host_list[@]} -gt 0 ]]; then
                        ( cmd_target_test "${host_list[@]}" ) || true
                    fi
                fi
                ;;
            3)
                read -r -p "新 Reality 目标站域名: " target || return 0
                if [[ -z "$target" ]]; then
                    continue
                fi
                if ! validate_hostname "$target"; then
                    warn "目标站不是合法主机名。"
                    continue
                fi
                read -r -p "将验证 TLS 1.3 + ALPN h2 并立即发布；继续？[y/N] " confirm || return 0
                if [[ "${confirm,,}" == "y" || "${confirm,,}" == "yes" ]]; then
                    run_sb_action client set target "$target" || true
                fi
                ;;
            4)
                say "  1) chrome  （sing-box ${SING_BOX_VERSION} 为 Chrome 133 + ML-KEM 两段握手）"
                say "  2) firefox （默认；与 Xray 一致，避开 Chrome 133 ML-KEM 两段握手）"
                say "  3) safari  （与 Xray 一致；单变量对比推荐）"
                say "  4) edge    （单包小指纹，兼容本服务端；勿用于 Xray 26.9.8+）"
                say "  5) ios     （单包小指纹，兼容本服务端；勿用于 Xray 26.9.8+）"
                say "  6) qq      （单包小指纹，兼容本服务端；勿用于 Xray 26.9.8+）"
                say "  0) 取消"
                read -r -p "选择指纹: " fp_choice || return 0
                case "$fp_choice" in
                    1) fp="chrome" ;;
                    2) fp="firefox" ;;
                    3) fp="safari" ;;
                    4) fp="edge" ;;
                    5) fp="ios" ;;
                    6) fp="qq" ;;
                    0) continue ;;
                    *) warn "无效选择。"; continue ;;
                esac
                read -r -p "确认切换指纹为 ${fp} 并立即发布？[y/N] " confirm || return 0
                if [[ "${confirm,,}" == "y" || "${confirm,,}" == "yes" ]]; then
                    run_sb_action client set fingerprint "$fp" || true
                fi
                ;;
            0) return 0 ;;
            *) warn "无效选择。" ;;
        esac
    done
}

show_menu() {
    require_runtime
    require_state
    local choice
    while true; do
        say ""
        say "SB 管理菜单"
        say "  1) 状态"
        say "  2) 服务端配置（凭据已隐藏）"
        say "  3) 三条订阅链接"
        say "  4) 发布与回滚"
        say "  5) 目标站测试与指纹切换"
        say "  6) 凭据与安全"
        say "  7) 日志与诊断"
        say "  8) 更新分流模式（刷新规则集）"
        say "  9) 重新生成客户端配置（本地）"
        say " 10) 修改端口"
        say " 11) 重启 sing-box 内核"
        say " 12) 帮助"
        say "  0) 退出"
        read -r -p "选择: " choice || return 0
        case "$choice" in
            1) cmd_status || true ;;
            2) server_config_redacted || true ;;
            3) cmd_links || true ;;
            4) menu_publish ;;
            5) menu_reality_tuning ;;
            6) menu_credentials ;;
            7)
                say "  1) sing-box 日志"
                say "  2) Caddy 日志"
                say "  3) doctor 诊断"
                local diagnostic service_name log_lines
                read -r -p "选择: " diagnostic || continue
                case "$diagnostic" in
                    1|2)
                        if [[ "$diagnostic" == "1" ]]; then service_name="sing-box"; else service_name="caddy"; fi
                        read -r -p "行数 [100]: " log_lines || continue
                        [[ -n "$log_lines" ]] || log_lines="100"
                        cmd_logs "$service_name" "$log_lines" || true
                        ;;
                    3) cmd_doctor || true ;;
                esac
                ;;
            8) run_sb_action rules refresh || true ;;
            9) run_sb_action apply || true ;;
            10) menu_ports ;;
            11) menu_restart_singbox ;;
            12) cmd_help ;;
            0) return 0 ;;
            *) warn "无效选择。" ;;
        esac
    done
}

main() {
    local command="${1:-}"
    [[ $# -gt 0 ]] && shift
    case "$command" in
        "")
            if [[ -t 0 && -t 1 ]]; then
                show_menu
            else
                cmd_help
            fi
            ;;
        install) with_lock cmd_install "$@" ;;
        apply) with_lock cmd_apply "$@" ;;
        rollback) with_lock cmd_rollback "$@" ;;
        status) cmd_status "$@" ;;
        restart) with_lock cmd_restart "$@" ;;
        links) cmd_links "$@" ;;
        target)
            [[ "${1:-}" == "test" ]] || die "用法：sb target test [host ...]"
            shift
            cmd_target_test "$@"
            ;;
        creds) cmd_creds "$@" ;;
        rules) with_lock cmd_rules "$@" ;;
        sync|update) with_lock cmd_sync "$@" ;;
        logs) cmd_logs "$@" ;;
        doctor) cmd_doctor "$@" ;;
        uninstall) with_lock cmd_uninstall "$@" ;;
        client)
            local action="${1:-}"
            [[ $# -gt 0 ]] && shift
            case "$action" in
                show) cmd_client_show "$@" ;;
                set) with_lock cmd_client_set "$@" ;;
                rotate) with_lock cmd_client_rotate "$@" ;;
                *) die "用法：sb client <show|set|rotate> ..." ;;
            esac
            ;;
        help) cmd_help ;;
        version) cmd_version ;;
        __render)
            [[ $# -eq 2 ]] || die "用法：bash sb.sh __render <state.json> <outdir>"
            validate_state_file "$1"
            render_state "$1" "$2"
            ok "渲染完成：$2"
            ;;
        *)
            die "未知命令：$command。运行 sb help 查看用法。"
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
