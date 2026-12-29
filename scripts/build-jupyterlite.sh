#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENV_DIR="${VENV_DIR:-$ROOT_DIR/.venv-jlite}"
LITE_SRC_DIR="${LITE_SRC_DIR:-$ROOT_DIR/Tools/jupyterlite}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/Public/jupyterlite}"
TEMP_BUILD_DIR="${TEMP_BUILD_DIR:-}"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-}"

JUPYTER_BIN="$VENV_DIR/bin/jupyter"
if [[ ! -x "$JUPYTER_BIN" ]]; then
  echo "missing $JUPYTER_BIN" >&2
  echo "Run scripts/setup-jupyterlite.sh first." >&2
  exit 1
fi

# Preflight the tools the tail of this script needs. Checked HERE rather than
# where they are used because the xeus kernel build in between takes ~15 minutes
# and downloads two conda environments — discovering a missing `rsync` only at
# the final copy throws all of that away, with the build output already removed
# by the EXIT trap. Ask for seconds up front instead.
for tool in rsync; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "missing required tool: $tool" >&2
    echo "Install it before rebuilding (Debian/Ubuntu: apt-get install -y $tool)." >&2
    exit 1
  fi
done

if [[ ! -f "$LITE_SRC_DIR/jupyter-lite.json" ]]; then
  echo "missing lite source config: $LITE_SRC_DIR/jupyter-lite.json" >&2
  exit 1
fi

TMP_LITE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/chickadee-jlite-src.XXXXXX")"
if [[ -n "$TEMP_BUILD_DIR" ]]; then
  rm -rf "$TEMP_BUILD_DIR"
else
  TEMP_BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/chickadee-jlite-out.XXXXXX")"
fi
trap 'rm -rf "$TMP_LITE_DIR" "$TEMP_BUILD_DIR"' EXIT
cp "$LITE_SRC_DIR/jupyter-lite.json" "$TMP_LITE_DIR/jupyter-lite.json"
# The settings overrides (theme, the hidden Notebook 7 chrome) for the
# Chickadee extension; `jupyter lite build` writes them into jupyter-lite.json.
cp "$LITE_SRC_DIR/overrides.json" "$TMP_LITE_DIR/overrides.json"

BUILD_ARGS=(--lite-dir "$TMP_LITE_DIR" --output-dir "$TEMP_BUILD_DIR")
if [[ -n "$SOURCE_DATE_EPOCH" ]]; then
  BUILD_ARGS+=(--source-date-epoch "$SOURCE_DATE_EPOCH")
fi

# Kernels via jupyterlite-xeus, each from its OWN emscripten-forge env —
# Tools/jupyterlite/environment-<language>.yml (today xpython, xr, xlua and
# xoctave).
#
# The envs are separate on purpose. jupyterlite-xeus packs one
# `kernel_packages` payload per env and a kernel fetches its whole env at boot,
# so a single shared Python+R env made every Python boot pull all of r-base and
# every R boot pull numpy/pandas/matplotlib — slow enough to time out the editor
# probes ("kernel never reported idle"). `prefix` is list-valued, so passing it
# once per env yields one payload each.
#
# NOTE: the `chickadee-*` naming is load-bearing, not cosmetic — the module-index
# step at the end of this script globs `Public/jupyterlite/xeus/chickadee-*`, so
# an env named anything else is skipped silently and ships with no index.
#
# Built ONLY where micromamba is available: each env is installed from its lock
# at build time, which needs network to repo.prefix.dev. Where it is
# absent (the ordinary jupyterlite.yml build), this step is skipped and the
# committed Public/jupyterlite/xeus/ is treated as authoritative — the
# reproducibility check excludes that path and scripts/check-xeus-vendored.sh
# guards its integrity.
#
# "CI cannot do this" was the standing belief and it was WRONG: a hosted runner
# has unrestricted network and micromamba is one ~7 MB download.
# .github/workflows/revendor-kernels.yml does exactly that. The skip above is
# now a deliberate choice about WHERE a ~100 MB regenerated diff belongs, not a
# capability limit.
#
# EACH KERNEL IS INSTALLED FROM ITS LOCK, at a fixed path, and handed to
# jupyterlite-xeus as a prefix (scripts/create-kernel-prefix.py). It never
# solves an environment file here. A rebuild changes a package only when a lock
# in Tools/jupyterlite/locks/ changes (scripts/lock-kernel-envs.py), and two
# builds from the same locks give the same kernel bytes, because the install
# path written into each kernel binary is always the same.
#
# The environments are FOUND, not listed: every environment-*.yml in
# $LITE_SRC_DIR is built, from locks/<its name>-lock.yml. A hand-written list
# here would let a new environment file be checked by the guards and never
# built.
XEUS_ENVS_PRESENT=()
for env_path in "$LITE_SRC_DIR"/environment-*.yml; do
  [[ -f "$env_path" ]] && XEUS_ENVS_PRESENT+=("$(basename "$env_path")")
done
if [[ ${#XEUS_ENVS_PRESENT[@]} -gt 0 ]] && command -v micromamba >/dev/null 2>&1; then
  # /tmp/chickadee-xeus is where scripts/create-kernel-prefix.py installs the
  # kernel environments. Its path is fixed on purpose (see that script), so two
  # builds on one machine cannot share it. `mkdir` claims it atomically, and
  # only the build that claimed it removes it on exit.
  XEUS_PREFIX_ROOT=/tmp/chickadee-xeus
  if ! mkdir "$XEUS_PREFIX_ROOT" 2>/dev/null; then
    echo "build-jupyterlite: $XEUS_PREFIX_ROOT already exists. Another kernel build is running, or one stopped without cleaning up. Remove it when no build is running, then build again." >&2
    exit 1
  fi
  trap 'rm -rf "$TMP_LITE_DIR" "$TEMP_BUILD_DIR" "$XEUS_PREFIX_ROOT"' EXIT
  for env_file in "${XEUS_ENVS_PRESENT[@]}"; do
    prefix="$("$VENV_DIR/bin/python" "$ROOT_DIR/scripts/create-kernel-prefix.py" \
      "$LITE_SRC_DIR/$env_file" "$LITE_SRC_DIR/locks/${env_file%.yml}-lock.yml")"
    BUILD_ARGS+=(--XeusAddon.prefix "$prefix")
  done
  echo "build-jupyterlite: micromamba found — building the xeus kernels from the locks of ${XEUS_ENVS_PRESENT[*]}."
elif [[ ${#XEUS_ENVS_PRESENT[@]} -gt 0 ]]; then
  echo "build-jupyterlite: micromamba not found — skipping the xeus kernel build; the committed Public/jupyterlite/xeus/ is authoritative." >&2
fi

# Run in the temporary source directory, so the build's doit task database
# (.jupyterlite.doit.db, written to the current directory) is new each run and
# removed with that directory. A database kept from an earlier build marks tasks
# as up to date: with the kernel prefixes now at fixed paths, a second build
# skipped copying the kernels' labextensions and shipped without them.
(cd "$TMP_LITE_DIR" && "$JUPYTER_BIN" lite build "${BUILD_ARGS[@]}")

mkdir -p "$OUTPUT_DIR"

# Keep runtime notebook storage roots while refreshing all generated assets.
RSYNC_EXCLUDES=(--exclude 'files/' --exclude 'lab/files/' --exclude 'notebooks/files/')
# If this run did NOT build the xeus kernels (no micromamba) but a vendored set
# is already committed, preserve it — don't let --delete wipe the manually-built
# kernels that this environment can't reproduce.
if ! command -v micromamba >/dev/null 2>&1 && [[ -d "$OUTPUT_DIR/xeus" ]]; then
  RSYNC_EXCLUDES+=(--exclude 'xeus/' --exclude 'extensions/@jupyterlite/xeus-extension/')
  echo "build-jupyterlite: preserving the committed vendored xeus kernels (not rebuilt this run)." >&2
fi
rsync -a --delete "${RSYNC_EXCLUDES[@]}" "$TEMP_BUILD_DIR"/ "$OUTPUT_DIR"/

# Drop the bundle's source maps (~48 MB in ~270 files under build/). Nothing
# reads them: a browser fetches a map only when its developer tools are open,
# and that request then gets a 404. They were served to the public, copied
# into every image and rewritten by each JupyterLite bump. To debug the bundle
# with maps, run this build locally and keep its output.
find "$OUTPUT_DIR/build" -type f -name '*.map' -delete

mkdir -p "$OUTPUT_DIR/files" "$OUTPUT_DIR/lab/files" "$OUTPUT_DIR/notebooks/files"

python3 - "$OUTPUT_DIR/config-utils.js" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
text = text.replace(
    "const originalList = Object.keys(config || {})['federated_extensions'] || [];",
    "const originalList = (config || {}).federated_extensions || [];",
)
if (
    "allExtensions.sort((a, b) => a.name.localeCompare(b.name));\n  config.federated_extensions = allExtensions;\n  return config;"
    not in text
):
    text = text.replace(
        "allExtensions.sort((a, b) => a.name.localeCompare(b.name));\n  return config;",
        "allExtensions.sort((a, b) => a.name.localeCompare(b.name));\n  config.federated_extensions = allExtensions;\n  return config;",
    )
path.write_text(text)
PY

# Rewrite each kernel extension's Atomics.waitAsync polyfill worker from a data: URL
# to a blob: URL so it survives our CSP (worker-src 'self' blob:) and COEP —
# letting engines without native waitAsync (older Safari / iPadOS) boot the kernel
# cross-origin isolated. Idempotent; fails if the upstream polyfill string drifts.
#
# Globs EVERY federated extension. It was scoped to the pyodide-kernel extension,
# and the xeus extension ships the identical polyfill — so once Pyodide was
# retired, selftest leg 4 (which stubs out Atomics.waitAsync to force the polyfill
# path) had nothing patched left to exercise.
python3 "$ROOT_DIR/scripts/patch-waitasync-worker.py" "$OUTPUT_DIR"

# Inject the in-iframe kernel-boot diagnostics collector (jl-kernel-diagnostics.js)
# into the editor index.html documents. `jupyter lite build` regenerates those, so
# this re-adds the <script> tag every build. Idempotent.
python3 "$ROOT_DIR/scripts/patch-jupyterlite-diagnostics.py" "$OUTPUT_DIR"

# Stub the xeus extension's module-load fetch of the parselmouth conda->pip
# mapping (raw.githubusercontent.com), and cache-bust the extension's chunk +
# remoteEntry URLs so browsers holding pre-stub bytes under the immutable
# cache policy re-fetch them (see the script docstring). Our CSP (connect-src
# 'self') blocks the fetch by policy, so it can never succeed — un-patched it
# only emits a csp_violation + unhandledrejection diagnostics pair on every
# editor boot. Idempotent; fails if the upstream shapes drift.
python3 "$ROOT_DIR/scripts/patch-xeus-extension.py" "$OUTPUT_DIR"

# Remove the files that no kernel reads at run time from each kernel package:
# static archives, headers, manuals, CPython's test suite and the second copy
# of each kernel shared library. A kernel unpacks its whole environment into
# browser memory at boot, so an Octave boot unpacks about 150 MB less.
# Each rewritten archive gets a content-hash name (see the script docstring).
# It runs before the pyodide-http patch, which then patches the pruned bytes.
python3 "$ROOT_DIR/scripts/prune-kernel-packages.py" "$OUTPUT_DIR"

# Drop pyodide-http's Pyodide-only `to_js(dict_converter=...)` call from the
# vendored xeus-python env. xeus-python -> xeus-python-shell-lite ->
# pyodide-http is an unavoidable dependency chain, the shell calls patch_all()
# at kernel startup, and the first patched HTTP call (the notebook page's Drive
# mount) then dies on pyjs's to_js — leaving the kernel stuck at
# `kernel_starting` forever. Idempotent; fails if the upstream source drifts.
python3 "$ROOT_DIR/scripts/patch-xeus-python-http.py" "$OUTPUT_DIR"

# Write the package list of each env and the logo map (`resources`) of each
# kernel.json in one fixed order. The upstream build writes them in an order
# that changes from run to run, and the revendor check needs two builds from
# the same locks to give the same bytes (#3594). It runs after every step that
# writes these files, and before the derivation below reads them.
python3 "$ROOT_DIR/scripts/normalize-kernel-meta.py" "$OUTPUT_DIR"

# Derive the set of importable names each env provides, from that env's own
# package tarballs — Python modules and R libraries alike. The server reads these
# to reject a browser-graded script whose imports the fixed environment cannot
# satisfy, at the moment an instructor saves it rather than when a student
# submits. It MUST be regenerated
# whenever the env changes, which is why it lives here rather than being a
# separate manual step; scripts/check-xeus-vendored.sh fails if it drifts.
for env_dir in "$OUTPUT_DIR"/xeus/chickadee-*; do
  [ -d "$env_dir" ] && python3 "$ROOT_DIR/scripts/derive-kernel-modules.py" "$env_dir"
done

"$ROOT_DIR/scripts/verify-jupyterlite.sh" "$OUTPUT_DIR"
echo "JupyterLite rebuilt at $OUTPUT_DIR"
