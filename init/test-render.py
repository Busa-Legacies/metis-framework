#!/usr/bin/env python3
"""Render every profile with its example answers and check the result is clean and private-safe."""
import os, re, subprocess, sys, tempfile
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
fails = 0
for prof in sorted(os.listdir(os.path.join(ROOT, "profiles"))):
    ans = os.path.join(ROOT, "profiles", prof, "answers.example.json")
    out = tempfile.mkdtemp()
    subprocess.run([sys.executable, os.path.join(ROOT, "init", "render-profile.py"), "--profile", prof,
                    "--answers", ans, "--out", out], check=True)
    for dp, _, fs in os.walk(out):
        for f in fs:
            t = open(os.path.join(dp, f)).read()
            if re.search(r"\{\{[A-Za-z_]+\}\}", t):
                print(f"FAIL {prof}: unresolved token in {f}"); fails += 1
    subprocess.run(["git", "init", "-q"], cwd=out, check=True)
    subprocess.run(["git", "add", "-A"], cwd=out, check=True)
    if subprocess.run(["bash", "scripts/privacy-check.sh"], cwd=out).returncode:
        print(f"FAIL {prof}: privacy check"); fails += 1
print("render tests passed" if not fails else f"{fails} failure(s)")
sys.exit(1 if fails else 0)
