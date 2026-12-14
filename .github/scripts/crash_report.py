"""Summarise a simulator crash (.ips) into a few readable lines for a CI annotation."""
import json, sys, glob, os

out = []
for path in sorted(glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/*.ips"))):
    if "Soalef" not in os.path.basename(path):
        continue
    text = open(path, encoding="utf-8", errors="replace").read()
    head, _, body = text.partition("\n")
    try:
        r = json.loads(body)
    except Exception:
        out.append(text[:3000]); continue
    ex = r.get("exception", {})
    out.append(f"CRASH {os.path.basename(path)}: {ex.get('type')} {ex.get('signal')} {ex.get('subtype','')}")
    if r.get("termination"): out.append(f"termination: {r['termination'].get('indicator','')} {r['termination'].get('reasons','')}")
    if r.get("asi"): out.append(f"asi: {r['asi']}")
    if r.get("lastExceptionBacktrace"): out.append("lastExceptionBacktrace present")
    images = r.get("usedImages", [])
    threads = r.get("threads", [])
    frames = r.get("lastExceptionBacktrace") or next((t.get("frames", []) for t in threads if t.get("triggered")), [])
    for f in frames[:40]:
        img = images[f.get("imageIndex", 0)].get("name", "?") if images else "?"
        out.append(f"  {img}  {f.get('symbol', hex(f.get('imageOffset', 0)))}  {f.get('sourceFile','')}:{f.get('sourceLine','')}")
print("\n".join(out) if out else "NO_CRASH_REPORT")
