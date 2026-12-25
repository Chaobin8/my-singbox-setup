#!/usr/bin/env python3
"""Pick a Reality SNI by 10-round TLS 1.3 tests. Prefer HTTP/2, then least loss, then lowest latency."""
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
    raw = meta.get("reality_sni_candidates") or [] if isinstance(meta, dict) else []
    hosts = []
    for item in raw or CANDIDATES:
        host = str(item).strip().lower().rstrip(".")
        if host and host not in hosts:
            hosts.append(host)
    return hosts or list(CANDIDATES)


def probe_once(host):
    proc = subprocess.run(
        [
            "curl", "-4", "-o", "/dev/null", "-s",
            "--tlsv1.3", "--http2", "--connect-timeout", "3", "--max-time", "5",
            "-w", "%{time_appconnect} %{http_version}",
            f"https://{host}/",
        ],
        capture_output=True,
        text=True,
    )
    parts = (proc.stdout or "").strip().split()
    try:
        sec = float(parts[0]) if parts else 0.0
    except ValueError:
        sec = 0.0
    h2 = (parts[1] == "2") if len(parts) > 1 else False
    if proc.returncode == 0 and sec > 0:
        return sec * 1000, h2
    return None


def measure(host, rounds=ROUNDS):
    samples = []
    h2_ok = 0
    for _ in range(rounds):
        res = probe_once(host)
        if res is not None:
            ms, h2 = res
            samples.append(ms)
            if h2:
                h2_ok += 1
    ok = len(samples)
    loss = rounds - ok
    avg = (sum(samples) / ok) if ok else None
    return {"host": host, "ok": ok, "loss": loss, "avg": avg, "rounds": rounds, "h2": (ok > 0 and h2_ok == ok)}


def choose(meta=None, rounds=ROUNDS):
    fallback = "updates.cdn-apple.com"
    if isinstance(meta, dict) and meta.get("reality_sni"):
        fallback = str(meta["reality_sni"]).strip()
    hosts = load_candidates(meta)
    print(f"正在测试 {len(hosts)} 个冷门伪装域名，每个 {rounds} 轮（TLS 1.3 + HTTP/2）...", file=sys.stderr, flush=True)
    rows = [measure(host, rounds) for host in hosts]
    for idx, row in enumerate(rows):
        row["idx"] = idx
        if row["ok"]:
            proto = "h2" if row["h2"] else "h1"
            print(f"  {row['host']}: 成功 {row['ok']}/{rounds}  丢包 {row['loss']}  平均 {row['avg']:.0f}ms  {proto}", file=sys.stderr, flush=True)
        else:
            print(f"  {row['host']}: 成功 0/{rounds}  全部失败", file=sys.stderr, flush=True)
    ranked = sorted(rows, key=lambda r: (0 if r["h2"] else 1, r["loss"], r["avg"] if r["avg"] is not None else 10**9, r["idx"]))
    best = ranked[0]
    if best["ok"] == 0:
        print(f"全部失败，改用备用域名 {fallback}", file=sys.stderr, flush=True)
        return fallback, rows
    print(f"选中 {best['host']}（丢包 {best['loss']}，平均 {best['avg']:.0f}ms，{'h2' if best['h2'] else 'h1'}）", file=sys.stderr, flush=True)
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
