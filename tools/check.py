#!/usr/bin/env python3
"""Verify standalone bundles and compile every Luau source without executing it."""
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
subprocess.run([sys.executable, str(ROOT / "tools/build.py"), "--check"], check=True, cwd=ROOT)
compiler = shutil.which("luau-compile")
if not compiler:
    raise SystemExit("Install the Luau CLI (luau-compile) to run syntax checks.")
paths = sorted((ROOT / "src").rglob("*.lua")) + [ROOT / f"{role}_support.lua" for role in ("searcher", "killer")]
for path in paths:
    subprocess.run([compiler, str(path)], check=True, stdout=subprocess.DEVNULL)
    if "firebaseio.com" in path.read_text():
        raise SystemExit(f"Unexpected legacy backend in {path.relative_to(ROOT)}")
print(f"Compiled {len(paths)} Luau files; generated bundles match source.")
