import json, os, pathlib, re, urllib.request
src_p, out_dir = pathlib.Path("/etc/srs-sources.json"), pathlib.Path("/opt/srs")
for item in json.loads(src_p.read_text("utf-8")):
    tag, fmt = item["tag"], item.get("format", "binary")
    if not re.fullmatch(r"[A-Za-z0-9._-]+", tag): continue
    ext = ".json" if fmt == "source" else ".srs"
    dst = out_dir / (tag if tag.endswith(ext) else f"{tag}{ext}")
    tmp = out_dir / f".{dst.name}.tmp"
    ok = False
    for u in item["urls"]:
        try:
            req = urllib.request.Request(u, headers={"User-Agent": "sing-box-srs-sync"})
            with urllib.request.urlopen(req, timeout=20) as r:
                ct, body = (r.headers.get("Content-Type") or "").lower(), r.read()
                if r.getcode() != 200 or "text/html" in ct or len(body) < 64: raise RuntimeError("bad resp")
                if fmt == "source": json.loads(body.decode("utf-8"))
                elif body.lstrip()[:6].lower().startswith((b"<!doct", b"<html")): raise RuntimeError("html")
                tmp.write_bytes(body); tmp.chmod(0o644); os.replace(tmp, dst)
                print(f"[OK] {dst.name} ({len(body)}B)"); ok = True; break
        except Exception as e:
            if tmp.exists(): tmp.unlink()
            print(f"[WARN] {tag} <- {u}: {e}")
    if not ok: print(f"[ERR] {tag} 全部源失败，保留旧文件")
