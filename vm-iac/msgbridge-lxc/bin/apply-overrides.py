#!/usr/bin/env python3
"""Merge bridge-overrides.yaml into one bridge's generated config.yaml (in place).

usage: apply-overrides.py <overrides.yaml> <bridge> <port> <config.yaml> [KEY=VALUE ...]
  KEY=VALUE pairs fill @@KEY@@ placeholders (e.g. DP_TOKEN=..., TG_API_ID=...).
Deep merge: dicts merge key by key, everything else replaces. `bridge.permissions` and `double_puppet`
always replace (never merge), so upstream's "*": relay / example.com entries can't survive.
Needs python3-yaml. Comments in config.yaml are lost on rewrite (the upstream example config
for the same release is the commented reference).
"""
import sys, yaml

INT_KEYS = {"PORT", "TG_API_ID"}
# Maps replaced wholesale (upstream examples carry placeholder entries that must not survive).
REPLACE = {"bridge.permissions", "double_puppet"}


def fill(v, subs):
    if isinstance(v, dict):
        return {k: fill(x, subs) for k, x in v.items()}
    if isinstance(v, list):
        return [fill(x, subs) for x in v]
    if isinstance(v, str):
        for k in INT_KEYS:
            if v == f"@@{k}@@" and k in subs:
                return int(subs[k])
        for k, s in subs.items():
            v = v.replace(f"@@{k}@@", s)
        if "@@" in v:
            sys.exit(f"unfilled placeholder in {v!r}")
    return v


def merge(dst, src, path=""):
    for k, v in src.items():
        p = f"{path}.{k}" if path else k
        if p in REPLACE or not (isinstance(v, dict) and isinstance(dst.get(k), dict)):
            dst[k] = v
        else:
            merge(dst[k], v, p)


def main():
    if len(sys.argv) < 5:
        sys.exit(__doc__)
    ov_path, bridge, port, cfg_path, *kv = sys.argv[1:]
    subs = {"PORT": port, "NAME": bridge}
    subs.update(a.split("=", 1) for a in kv)
    ov = yaml.safe_load(open(ov_path))
    cfg = yaml.safe_load(open(cfg_path))
    merge(cfg, fill(ov["common"], subs))
    if bridge in ov:
        merge(cfg, fill(ov[bridge], subs))
    with open(cfg_path, "w") as f:
        yaml.safe_dump(cfg, f, sort_keys=False, allow_unicode=True)
    print(f"{bridge}: overrides applied -> {cfg_path}")


if __name__ == "__main__":
    main()
