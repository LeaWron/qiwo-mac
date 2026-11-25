"""Set bundled schemes to commit a confirmed candidate with one space."""
from pathlib import Path
import re
import sys
root = Path(sys.argv[1])
changed = []
for path in root.glob("*.schema.yaml"):
    original = path.read_text()
    updated = re.sub(r"(?m)^(\s*-\s*)fluid_editor(\s*(?:#.*)?)$", r"\1express_editor\2", original)
    if updated != original:
        path.write_text(updated)
        changed.append(path.name)
if changed:
    with (root / "QIWO-CHANGES.md").open("a") as output:
        output.write("\nQiwo macOS 0.1.6: use express_editor for single-space commits in " + ", ".join(changed) + ".\n")
