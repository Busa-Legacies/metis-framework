#!/usr/bin/env python3
"""Render a Metis profile into a new workspace folder from intake answers.

    python3 init/render-profile.py --profile solo --answers answers.json --out ~/new-workspace

The profile's base/ is always rendered; each pack named in answers["packs"] adds its files/
and contributes its pack.json fragments (project row, privacy line, playbook label, domain).
Every {{token}} must resolve: an unknown token is an error, never a silent blank.
"""
import argparse, json, os, re, shutil, stat, sys

PRONOUNS = {
    "he":   {"he": "he", "He": "He", "him": "him", "his": "his", "His": "His", "himself": "himself"},
    "she":  {"he": "she", "He": "She", "him": "her", "his": "her", "His": "Her", "himself": "herself"},
    "they": {"he": "they", "He": "They", "him": "them", "his": "their", "His": "Their", "himself": "themselves"},
}
TOKEN = re.compile(r"\{\{([A-Za-z_]+)\}\}")


def fill(text, values, where):
    def sub(m):
        key = m.group(1)
        if key not in values:
            raise SystemExit(f"unresolved token {{{{{key}}}}} in {where}")
        return values[key]
    # two passes: pack fragments may themselves hold tokens
    return TOKEN.sub(sub, TOKEN.sub(sub, text))


def build_values(ans, packs, root):
    v = {k: ans[k] for k in ("full_name", "first_name", "repo", "owner", "admin", "machine_id", "boundary_line")}
    v.update(PRONOUNS[ans.get("pronouns", "they")])
    v["framework_url"] = ans.get("framework_url", "https://github.com/Busa-Legacies/metis-framework")
    v["relation_suffix"] = f" {ans['relation']}" if ans.get("relation") else ""
    v["roles_md"] = "\n".join(f"  - {r}" for r in ans["roles"])
    v["uses_line"] = ans["uses"]
    org = ans.get("confidential_org") or {}
    v.update({"org_slug": org.get("slug", ""), "org_name": org.get("name", ""), "org_short": org.get("short", ""),
              "org_role": org.get("role", ""), "org_secrets": org.get("secrets", "")})
    frags = [json.load(open(os.path.join(root, "packs", p, "pack.json"))) for p in packs]
    v["project_rows"] = "\n".join(f["row"] for f in frags if "row" in f)
    v["privacy_lines"] = "\n".join(f["privacy"] for f in frags if "privacy" in f)
    v["playbook_extras"] = "".join(f.get("playbook", "") for f in frags)
    v["domains_json"] = json.dumps([fill(f["domain"], v, "pack.json") for f in frags if "domain" in f])
    return v


def render_tree(src, out, values):
    for dirpath, _, files in os.walk(src):
        for name in files:
            s = os.path.join(dirpath, name)
            rel = fill(os.path.relpath(s, src), values, "path")
            d = os.path.join(out, rel)
            os.makedirs(os.path.dirname(d), exist_ok=True)
            with open(s) as fh:
                text = fh.read()
            with open(d, "w") as fh:
                fh.write(fill(text, values, rel))
            shutil.copymode(s, d)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--profile", required=True)
    ap.add_argument("--answers", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "profiles", a.profile)
    ans = json.load(open(a.answers))
    packs = ans.get("packs", [])
    for p in packs:
        if not os.path.isdir(os.path.join(root, "packs", p)):
            raise SystemExit(f"unknown pack: {p}")
    if "confidential-org" in packs and not ans.get("confidential_org"):
        raise SystemExit("pack confidential-org needs answers.confidential_org")
    values = build_values(ans, packs, root)
    render_tree(os.path.join(root, "base"), a.out, values)
    for p in packs:
        render_tree(os.path.join(root, "packs", p, "files"), a.out, values)
    print(f"rendered profile '{a.profile}' with packs {packs} into {a.out}")


if __name__ == "__main__":
    main()
