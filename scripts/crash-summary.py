"""Print the useful parts of Apple .ips crash reports."""
import json, sys

for path in sys.argv[1:]:
    body = json.loads(open(path).read().split("\n", 1)[1])
    images = body.get("usedImages", [])
    print("==", path, body.get("osVersion", {}).get("train"), body.get("modelCode"))
    print("exception:", body.get("exception"), "termination:", body.get("termination"))
    print("messages:", body.get("asi"))
    def show(title, frames):
        print("--", title)
        for f in frames[:32]:
            i = f.get("imageIndex", -1)
            name = images[i].get("name", "?") if 0 <= i < len(images) else "?"
            print("  ", name, f.get("symbol") or hex(f.get("imageOffset", 0)), f.get("sourceFile", ""), f.get("sourceLine", ""))
    if body.get("lastExceptionBacktrace"):
        show("exception thrown at", body["lastExceptionBacktrace"])
    n = body.get("faultingThread", 0)
    if body.get("threads"):
        t = body["threads"][n]
        show(f"crashed thread {n} {t.get('queue', '')}", t["frames"])
