#!/usr/bin/env python3
"""Write the order-free kernel metadata in one fixed order (#3594).

Two builds from the same locks must give the same bytes (docs/jupyterlite.md),
because the `revendor` check compares a rebuild with the committed
`Public/jupyterlite`. Since the runner image `ubuntu26/20261214.36`, the
upstream build writes two files in an order that changes from run to run:

- `xeus/<env>/empack_env_meta.json`: the `packages` array. The packages,
  versions, builds and file names are the same; only their order changes.
- `xeus/<env>/<kernel>/kernel.json`: the `resources` map. jupyterlite-xeus
  builds it from a directory glob of the logo files, so its key order is the
  file system's order. In one run `logo-64x64` came before `logo-32x32`.

The loader does not depend on either order. The editor installs each package
of `packages` into its own place in the file system, and reads `resources` by
key. The grading loader (`Public/xeus-kernel-shared.js`) builds its
shared-library map in download completion order, not in `packages` order.

So this step sorts `packages` by name (then file name), and the keys of
`resources` and `metadata.shared` in each kernel.json. `metadata.shared` has
the upstream source order today; it is sorted as a precaution. Each file is
written in one fixed format. The step runs after every other step that writes
these files. Idempotent: a second run changes no byte.

Usage: normalize-kernel-meta.py <jupyterlite output dir>
"""

from __future__ import annotations

import json
import sys
from pathlib import Path


def normalize_meta(meta_path: Path) -> bool:
    """Sort `packages` in one env's empack_env_meta.json. True if it changed."""
    original = meta_path.read_text()
    meta = json.loads(original)
    packages = meta.get("packages")
    if not isinstance(packages, list):
        sys.exit(f"normalize-kernel-meta: {meta_path} has no packages array")
    meta["packages"] = sorted(
        packages, key=lambda p: (p.get("name", ""), p.get("filename", ""))
    )
    # The same format that patch-xeus-python-http.py writes.
    updated = json.dumps(meta, indent=2)
    if updated == original:
        return False
    meta_path.write_text(updated)
    return True


def normalize_kernel_spec(spec_path: Path) -> bool:
    """Sort `resources` and `metadata.shared` in one kernel.json. True if it changed."""
    original = spec_path.read_text()
    spec = json.loads(original)
    if isinstance(spec.get("resources"), dict):
        spec["resources"] = dict(sorted(spec["resources"].items()))
    metadata = spec.get("metadata")
    if isinstance(metadata, dict) and isinstance(metadata.get("shared"), dict):
        metadata["shared"] = dict(sorted(metadata["shared"].items()))
    # One compact format for every kernel. The other keys keep their order.
    updated = json.dumps(spec)
    if updated == original:
        return False
    spec_path.write_text(updated)
    return True


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: normalize-kernel-meta.py <jupyterlite output dir>")
    xeus_dir = Path(sys.argv[1]) / "xeus"
    env_dirs = sorted(d for d in xeus_dir.glob("chickadee-*") if d.is_dir())
    if not env_dirs:
        sys.exit(f"normalize-kernel-meta: no chickadee-* env under {xeus_dir}")
    for env_dir in env_dirs:
        meta_path = env_dir / "empack_env_meta.json"
        if not meta_path.is_file():
            sys.exit(f"normalize-kernel-meta: {env_dir.name} has no empack_env_meta.json")
        changed = [meta_path.name] if normalize_meta(meta_path) else []
        specs = sorted(env_dir.glob("*/kernel.json"))
        if not specs:
            sys.exit(f"normalize-kernel-meta: {env_dir.name} has no kernel.json")
        for spec_path in specs:
            if normalize_kernel_spec(spec_path):
                changed.append(str(spec_path.relative_to(env_dir)))
        print(f"normalize-kernel-meta: {env_dir.name}: "
              + (", ".join(changed) if changed else "already in order"))


if __name__ == "__main__":
    main()
