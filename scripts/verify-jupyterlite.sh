#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${1:-$ROOT_DIR/Public/jupyterlite}"
CONFIG_PATH="$BUILD_DIR/jupyter-lite.json"

if [[ ! -f "$CONFIG_PATH" ]]; then
  echo "missing config: $CONFIG_PATH" >&2
  exit 1
fi

python3 - "$CONFIG_PATH" "$BUILD_DIR" <<'PY'
import json
import pathlib
import sys

config_path = pathlib.Path(sys.argv[1])
build_dir = pathlib.Path(sys.argv[2])
cfg = json.loads(config_path.read_text())
data = cfg.get("jupyter-config-data", {})

def fail(message: str) -> None:
    print(message, file=sys.stderr)
    sys.exit(1)

# The editor's Python kernel is xeus-python (`xpython`). The Pyodide kernel
# extension was retired in v0.5.19; both kernels are xeus now, so the assertions
# that used to pin pyodideUrl and the piplite sha-cascade are gone with it.
if data.get("defaultKernelName") != "xpython":
    fail("defaultKernelName must be 'xpython'")

if data.get("fullLabextensionsUrl") != "./extensions":
    fail("fullLabextensionsUrl must be './extensions'")

# Nothing may reintroduce a Pyodide dependency by the back door: the whole point
# of the retirement is that no code path loads it, so a reappearing federated
# extension or plugin setting is a regression, not a config detail.
federated = data.get("federated_extensions", [])
names = {entry.get("name") for entry in federated if isinstance(entry, dict)}
settings = data.get("litePluginSettings", {})
for name in sorted(names) + sorted(settings):
    if "pyodide" in name:
        fail(
            f"{name} is back in jupyter-lite.json. Pyodide was retired in v0.5.19 "
            "along with the vendored Public/pyodide it needed; re-adding the kernel "
            "means re-vendoring ~465 MB and restoring its CSP allowances."
        )

# Chickadee's extension draws the theme and answers the page's chickadee:*
# commands. A build without it loads, but the page's toolbar then drives an
# editor with its own chrome and no events (notebook views, NB2).
if "@chickadee/jupyterlite-extension" not in names:
    fail("@chickadee/jupyterlite-extension is missing from federated_extensions")
chickadee_static = build_dir / "extensions" / "@chickadee" / "jupyterlite-extension" / "static"
if not list(chickadee_static.glob("remoteEntry.*.js")):
    fail(f"missing extension asset: no remoteEntry.*.js under {chickadee_static}")
overrides = data.get("settingsOverrides", {})
if overrides.get("@jupyterlab/apputils-extension:themes", {}).get("theme") != "Chickadee":
    fail("settingsOverrides must make the Chickadee theme the default")
if overrides.get("@jupyter-notebook/application-extension:top", {}).get("visible") != "no":
    fail("settingsOverrides must hide the Notebook top area")

# The xeus extension is what actually serves both kernels now.
xeus_static = build_dir / "extensions" / "@jupyterlite" / "xeus-extension" / "static"
remote_entries = [
    p for p in sorted(xeus_static.glob("remoteEntry.*.js")) if not p.name.endswith(".map")
]
if not remote_entries:
    fail(f"missing extension asset: no remoteEntry.*.js under {xeus_static}")
if len(remote_entries) > 1:
    fail(f"unexpected: multiple remoteEntry.*.js under {xeus_static}: {[p.name for p in remote_entries]}")

config_utils = (build_dir / "config-utils.js").read_text()
if "const originalList = (config || {}).federated_extensions || [];" not in config_utils:
    fail("config-utils.js is missing federated extension list fix")
if "config.federated_extensions = allExtensions;" not in config_utils:
    fail("config-utils.js is missing federated extension assignment fix")

# The Atomics.waitAsync polyfill worker must be the blob: form
# (scripts/patch-waitasync-worker.py). A data: worker is blocked by our CSP
# (worker-src 'self' blob:) and COEP, so an un-patched chunk hangs the kernel on
# engines without native waitAsync (older Safari / iPadOS).
#
# Scans EVERY federated extension, not one. This guard and its patch script were
# scoped to the pyodide-kernel extension, and the xeus extension ships the
# identical polyfill — in the kernel Chickadee actually runs, for both languages.
# A per-extension scope is how that went unseen; a glob is how it stays seen.
# Retiring Pyodide made it load-bearing rather than merely tidy: selftest leg 4
# stubs out Atomics.waitAsync to force the polyfill path, and with the pyodide
# extension gone the xeus chunks are the only ones left for it to exercise.
data_worker_chunks = [
    p.name
    for p in sorted((build_dir / "extensions").glob("@jupyterlite/*/static/*.js"))
    if "data:application/javascript,onmessage" in p.read_text()
]
if data_worker_chunks:
    fail(
        f"a waitAsync polyfill still uses a data: worker in {data_worker_chunks} — "
        "run scripts/patch-waitasync-worker.py (build-jupyterlite.sh does this)."
    )

# Chickadee's in-iframe scripts must be injected into their editor documents
# (scripts/patch-jupyterlite-diagnostics.py): the kernel-boot diagnostics
# collector (notebooks + repl — without it the kernel boot is invisible again)
# and the cell-perf coalescer (notebooks — without it the per-output forced
# reflow returns and the freeze watchdog starts firing again). A `jupyter lite
# build` regenerates these index.html files and would drop the <script> tags.
# Assert each tag is present so a rebuild that forgets the patch fails here,
# not silently in front of a student. Every tag carries a ?v=<hash> derived
# from its script's bytes (cache-buster); assert the hash matches the current
# script so a stale tag — which would serve students an old cached copy after
# the script changed — fails here, not silently in the browser.
import hashlib
import re

for script_name, indexes in (
    ("jl-kernel-diagnostics.js", ("notebooks/index.html", "repl/index.html")),
    ("jl-cell-perf-patch.js", ("notebooks/index.html",)),
):
    script_source = build_dir.parent / script_name
    if not script_source.is_file():
        fail(f"missing injected-script source: {script_source}")
    expected_hash = hashlib.sha256(script_source.read_bytes()).hexdigest()[:8]
    tag_pattern = re.compile(
        r'<script src="/' + re.escape(script_name) + r'\?v=([0-9a-f]+)"></script>')
    for rel in indexes:
        index_path = build_dir / rel
        if not index_path.is_file():
            fail(f"missing editor document: {index_path}")
        found = tag_pattern.search(index_path.read_text())
        if not found:
            fail(
                f"{rel} is missing the cache-busted {script_name} tag — "
                "run scripts/patch-jupyterlite-diagnostics.py (build-jupyterlite.sh does this)."
            )
        if found.group(1) != expected_hash:
            fail(
                f"{rel} has a stale {script_name} cache-buster "
                f"(?v={found.group(1)}, expected ?v={expected_hash}) — the script changed "
                "but the tag was not re-patched; run scripts/patch-jupyterlite-diagnostics.py."
            )

# The vendored xeus extension must not fetch the parselmouth conda->pip mapping
# from raw.githubusercontent.com at module load (scripts/patch-xeus-extension.py
# stubs it; build-jupyterlite.sh applies it). The CSP (connect-src 'self')
# blocks the request by policy — student IPs must not reach third-party hosts —
# so an un-patched chunk can never fetch it anyway; it just emits a
# csp_violation + unhandledrejection diagnostics pair on every editor boot.
# Skipped when the extension isn't vendored: check-xeus-vendored.sh owns
# presence.
xeus_static = build_dir / "extensions" / "@jupyterlite" / "xeus-extension" / "static"
if xeus_static.is_dir():
    unpatched = [
        p.name
        for p in sorted(xeus_static.glob("*.js"))
        if "raw.githubusercontent.com/prefix-dev/parselmouth" in p.read_text()
    ]
    if unpatched:
        fail(
            "xeus-extension chunks still fetch the parselmouth mapping from "
            f"raw.githubusercontent.com: {unpatched} — run "
            "scripts/patch-xeus-extension.py (build-jupyterlite.sh does this)."
        )

    # The same patch's cache-buster chain must be intact (its stage 2). The
    # extension's hashed chunks are served immutable for a year; the stub
    # changed bytes in place under unchanged names, so clients that loaded the
    # editor pre-stub hold the fetch-bearing chunks immutably and only a URL
    # change reaches them. Assert (a) no loader file still mints bare
    # `.js?v=<hash>` chunk URLs, and (b) the federated `load` for the xeus
    # extension carries the buster and names a file that exists — so a rebuild
    # that drops the buster, or a remoteEntry rename that outruns the config,
    # fails here instead of stranding stale caches (or 404ing the extension).
    bare_template = [
        p.name
        for p in sorted(xeus_static.glob("*.js"))
        if '".js?v="' in p.read_text()
    ]
    if bare_template:
        fail(
            f"xeus-extension loader files still mint un-busted chunk URLs: {bare_template} "
            "— run scripts/patch-xeus-extension.py (build-jupyterlite.sh does this)."
        )
    # The coincident wait helper must treat a synchronous native waitAsync
    # result as resolved (scripts/patch-waitasync-worker.py, stage 2, #3437).
    # Un-guarded, a race on Chromium throws "S(...).value.then is not a
    # function" and the kernel never leaves kernel_starting.
    # Every chunk that carries the helper must be guarded, not just one.
    helper_chunks = [
        p for p in sorted((build_dir / "extensions").glob("@jupyterlite/*/static/*.js"))
        if '"timed-out"===' in p.read_text()
    ]
    unguarded = [p.name for p in helper_chunks if "/*ck:waitAsync-sync*/" not in p.read_text()]
    if not helper_chunks or unguarded:
        fail(
            "kernel extension chunks lack the synchronous-waitAsync guard: "
            f"{unguarded or 'no wait helper found'} — run "
            "scripts/patch-waitasync-worker.py (build-jupyterlite.sh does this)."
        )
    xeus_entry = next(
        (
            e
            for e in federated
            if isinstance(e, dict) and e.get("name") == "@jupyterlite/xeus-extension"
        ),
        None,
    )
    if xeus_entry is None:
        fail("xeus extension is vendored but missing from federated_extensions")
    xeus_load = xeus_entry.get("load", "")
    if "?ck" not in xeus_load:
        fail(
            f"xeus federated load {xeus_load!r} lacks the ?ck cache buster — run "
            "scripts/patch-xeus-extension.py (build-jupyterlite.sh does this)."
        )
    load_file = build_dir / "extensions" / "@jupyterlite" / "xeus-extension" / xeus_load.split("?", 1)[0]
    if not load_file.is_file():
        fail(f"xeus federated load points at a missing file: {load_file}")

print("JupyterLite verification passed.")
PY
