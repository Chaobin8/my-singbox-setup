#!/usr/bin/env python3
"""Pick a Reality SNI by 10-round TLS connect tests. Least loss, then lowest latency."""
import json
import subprocess
import sys

ROUNDS = 10
CANDIDATES = [
    "updates.cdn-apple.com",
    "swdist.apple.com",
    "mesu.apple.com",
    "appldnld.apple.com",
    "xp.apple.com",
    "configuration.apple.com",
    "software.download.prss.microsoft.com",
    "dl.delivery.mp.microsoft.com",
]


def load_candidates(meta):
    raw = []
    if isinstance(meta, dict):
        raw = meta.get("reality_sni_candidates") or []
    hosts = []
    for item in raw or CANDIDATES:
        host = str(item).strip().lower().rstrip(".")
        if host and host not in hosts:
            hosts.append(host)
    return hosts or list(CANDIDATES)


def probe_once(host):
    proc = subprocess.run(
        [
            "curl", "-o", "/dev/null", "-s",
            "--tlsv1.3", "--connect-timeout", "3", "--max-time", "5",
            "-w", "%{time_connect}",
            f"https://{host}/",
        ],
        capture_output=True,
        text=True,
    )
    try:
        sec = float((proc.stdout or "").strip() or "0")
    except ValueError:
        sec = 0.0
    if proc.returncode == 0 and sec > 0:
        return sec * 1000
    return None


def measure(host, rounds=ROUNDS):
    samples = []
    for _ in range(rounds):
        ms = probe_once(host)
        if ms is not None:
            samples.append(ms)
    ok = len(samples)
    loss = rounds - ok
    avg = (sum(samples) / ok) if ok else None
    return {"host": host, "ok": ok, "loss": loss, "avg": avg, "rounds": rounds}


def choose(meta=None, rounds=ROUNDS):
    fallback = "updates.cdn-apple.com"
    if isinstance(meta, dict) and meta.get("reality_sni"):
        fallback = str(meta["reality_sni"]).strip()
    hosts = load_candidates(meta)
    print(f"正在测试 {len(hosts)} 个冷门伪装域名，每个 {rounds} 轮（TLS 1.3 连接）...", file=sys.stderr)
    rows = [measure(host, rounds) for host in hosts]
    for idx, row in enumerate(rows):
        row["idx"] = idx
        if row["ok"]:
            print(f"  {row['host']}: 成功 {row['ok']}/{rounds}  丢包 {row['loss']}  平均 {row['avg']:.0f}ms", file=sys.stderr)
        else:
            print(f"  {row['host']}: 成功 0/{rounds}  全部失败", file=sys.stderr)
    ranked = sorted(rows, key=lambda r: (r["loss"], r["avg"] if r["avg"] is not None else 10**9, r["idx"]))
    best = ranked[0]
    if best["ok"] == 0:
        print(f"全部失败，改用备用域名 {fallback}", file=sys.stderr)
        return fallback, rows
    print(f"选中 {best['host']}（丢包 {best['loss']}，平均 {best['avg']:.0f}ms）", file=sys.stderr)
    return best["host"], rows


def main():
    meta = None
    if len(sys.argv) > 1 and sys.argv[1] not in ("-", ""):
        with open(sys.argv[1], encoding="utf-8") as fh:
            meta = json.load(fh)
    host, _rows = choose(meta)
    print(host)


if __name__ == "__main__":
    main()
