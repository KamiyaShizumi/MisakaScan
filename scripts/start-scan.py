"""Locate only the bundled scan modules before invoking the preview."""

from pathlib import Path
import runpy
import sys


script = Path(sys.argv[1]).resolve()
if script.parent != Path(__file__).resolve().parent or script.name != "preview-review.py":
    raise ValueError("Invalid Misaka Scan entry script.")
mode = sys.argv[2]
sys.path.insert(0, str(script.parent))
sys.argv = [str(script), "--wia"]
if mode != "preview":
    sys.argv.extend(("--scan-job", mode))
sys.argv.append("--auto-preview")
runpy.run_path(str(script), run_name="__main__")
