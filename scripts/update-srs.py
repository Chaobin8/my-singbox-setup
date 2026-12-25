#!/usr/bin/env python3
import json
import os
import pathlib
import re
import urllib.request

src_p = pathlib.Path("/etc/srs-sources.json")
out_dir = pathlib.Path("/opt/srs")
out_dir.mkdir(parents=True, exist_ok=True)

try:
    sources = json.loads(src_p.read_text("utf-8"))
except Exception as e:
    print(f"[ERR] 读取源配置失败: {e}")
    raise SystemExit(1)

for item in sources:
    tag = item.get("tag", "")
    fmt = item.get("format", "binary")
    if not re.fullmatch(r"[A-Za-z0-9._-]+", tag):
        print(f"[WARN] 跳过非法 tag: {tag}")
        continue
    ext = ".json" if fmt == "source" else ".srs"
    dst = out_dir / (tag if tag.endswith(ext) else f"{tag}{ext}")
    tmp = out_dir / f".{dst.name}.tmp"
    ok = False
    for u in item.get("urls", []):
        try:
            req = urllib.request.Request(u, headers={"User-Agent": "sing-box-srs-sync/1.0"})
            with urllib.request.urlopen(req, timeout=30) as r:
                ct = (r.headers.get("Content-Type") or "").lower()
                body = r.read()
                if r.getcode() != 200 or "text/html" in ct or len(body) < 64:
                    raise RuntimeError("bad response")
                if fmt == "source":
                    json.loads(body.decode("utf-8"))
                elif body.lstrip()[:6].lower().startswith((b"<!doct", b"<html")):
                    raise RuntimeError("html content")
                tmp.write_bytes(body)
                tmp.chmod(0o644)
                os.replace(tmp, dst)
                print(f"[OK] {dst.name} ({len(body)}B)")
                ok = True
                break
        except Exception as e:
            if tmp.exists():
                tmp.unlink()
            print(f"[WARN] {tag} <- {u}: {e}")
    if not ok:
        print(f"[ERR] {tag} 全部源失败，保留旧文件")