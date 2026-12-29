#!/usr/bin/env python3
"""Patch the vended JupyterLite kernel extensions so their Atomics.waitAsync
polyfill spawns its helper worker from a blob: URL instead of a data: URL.

RENAMED AND RE-SCOPED when Pyodide was retired. This was written for the
pyodide-kernel extension, but the xeus extension — the one Chickadee actually
runs, for both languages — ships the IDENTICAL polyfill, and it was never
covered. Deleting this script with the rest of the Pyodide removal would have
looked like cleanup while quietly leaving the hazard in the kernel that matters.
The glob is now every federated extension.

A kernel extension polyfills Atomics.waitAsync — on engines that lack it natively
(older Safari / iPadOS) — with `new Worker("data:application/javascript,…")`. A
data: worker is blocked by our CSP (`worker-src 'self' blob:`) AND by COEP
require-corp on the cross-origin-isolated editor, so the kernel hangs ("Kernel
Unknown"-class). A blob: worker is same-origin, inherits the page's COEP, and is
already permitted by the CSP — so this lets those engines boot the kernel WITH
cross-origin isolation (SharedArrayBuffer) intact, no fallback needed.

Stage 2 — a synchronous waitAsync result (#3437). The same extensions wrap
waitAsync in a helper, minified as `S=(A,g)=>A?G(g,0):(...,k)`, whose caller
always does `S(...).value.then(...)`. A native `Atomics.waitAsync` (Chromium,
Firefox) returns `{async:false,value:"not-equal"}` without a promise when the
worker has already written its answer before the main thread starts to wait.
Then `.value.then` throws "S(...).value.then is not a function", and the
kernel never leaves `kernel_starting`. It is a timing race: jupyterlite-core
0.8.8 made it fail twice in a row in the chromium lifecycle probe. The patch
maps a synchronous result to the helper's own already-resolved value `k`
(`{value:{then:A=>A()}}`, which its blocking branch returns), because
"not-equal" means the answer is already there.

Run from build-jupyterlite.sh after the bundle is generated. Idempotent:
re-running once patched is a no-op. Fails loudly if the polyfill string is found
in neither its original nor its patched form (an upstream change to re-examine —
which SMOKE_SIMULATE_NO_WAITASYNC would also catch at runtime), and if any chunk
that carries the wait helper is left without the stage 2 guard.
"""
import pathlib
import re
import sys

OLD = (
    'new Worker("data:application/javascript,'
    "onmessage%3D(%7Bdata%3Ab%7D)%3D%3E(Atomics.wait(b%2C0)%2CpostMessage(0))\")"
)
NEW = (
    "new Worker(URL.createObjectURL(new Blob("
    '["onmessage=({data:b})=>(Atomics.wait(b,0),postMessage(0))"],'
    '{type:"application/javascript"})))'
)

STATIC_GLOB = "extensions/@jupyterlite/*/static/*.js"

# Stage 2. The coincident wait helper, matched by structure, not by its
# minified names: `=(A,g)=>A?W(g,0):(T?((..)=>{for(;"timed-out"===w(..);)..})(g,..,T):w(g,0),K)`.
# Group 1 and 2 are the parameters, 3 the waitAsync function, 6 the resolved
# value. Only the `A?W(g,0):` head is rewritten.
WAIT_HELPER = re.compile(
    r'=\((\w+),(\w+)\)=>\1\?(\w+)\(\2,0\):'
    r'\((\w+)\?\(\(\w+,\w+,\w+\)=>\{for\(;"timed-out"===(\w+)\(\w+,0,0,\w+\);\)\w+\(\)\}\)'
    r'\(\2,\w+,\4\):\5\(\2,0\),(\w+)\)'
)
SYNC_MARK = "/*ck:waitAsync-sync*/"


def guard_sync_result(match: re.Match[str]) -> str:
    a, g, wait_async, resolved = match.group(1), match.group(2), match.group(3), match.group(6)
    head = f"=({a},{g})=>{a}?{wait_async}({g},0):"
    guarded = (
        f"=({a},{g})=>{a}?{SYNC_MARK}(ckW=>ckW.async===!1?{resolved}:ckW)"
        f"({wait_async}({g},0)):"
    )
    whole = match.group(0)
    return guarded + whole[len(head):]


# A chunk that carries the coincident wait helper in any form. Each such chunk
# must end guarded: a guard derivation asserts its own completeness, so a
# shape change in one chunk fails here and does not ship unguarded.
HELPER_SIGNAL = '"timed-out"==='


def patch_sync_results(chunks: list[pathlib.Path]) -> int:
    """Stage 2. Returns a process exit code."""
    rewritten = 0
    unguarded: list[str] = []
    for chunk in chunks:
        text = chunk.read_text()
        updated, count = WAIT_HELPER.subn(guard_sync_result, text)
        if count:
            chunk.write_text(updated)
            rewritten += count
        if HELPER_SIGNAL in updated and SYNC_MARK not in updated:
            unguarded.append(chunk.name)
    if unguarded:
        print(
            "patch-waitasync-worker: FAIL — the coincident wait helper is in "
            f"{unguarded} but WAIT_HELPER does not match it. A vended kernel extension "
            "likely changed; re-examine WAIT_HELPER (#3437).",
            file=sys.stderr,
        )
        return 1
    guarded = sum(c.read_text().count(SYNC_MARK) for c in chunks)
    if not guarded:
        print(
            "patch-waitasync-worker: FAIL — no coincident wait helper found in any chunk. "
            "A vended kernel extension likely changed; re-examine WAIT_HELPER (#3437).",
            file=sys.stderr,
        )
        return 1
    if rewritten:
        print(f"patch-waitasync-worker: guarded {rewritten} wait helper(s) against a synchronous waitAsync result")
    else:
        print(f"patch-waitasync-worker: {guarded} wait helper(s) already guarded — no-op")
    return 0


def main() -> int:
    root = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path("Public/jupyterlite")
    chunks = sorted(root.glob(STATIC_GLOB))
    if not chunks:
        print(
            f"patch-waitasync-worker: FAIL — no kernel chunks under {root}/{STATIC_GLOB}",
            file=sys.stderr,
        )
        return 1

    rewritten = 0
    already = 0
    for chunk in chunks:
        text = chunk.read_text()
        if OLD in text:
            count = text.count(OLD)
            chunk.write_text(text.replace(OLD, NEW))
            rewritten += count
        elif NEW in text:
            already += text.count(NEW)

    if rewritten:
        print(f"patch-waitasync-worker: rewrote {rewritten} data:→blob: worker(s)")
        return patch_sync_results(chunks)
    if already:
        print(f"patch-waitasync-worker: already patched ({already} blob: worker(s)) — no-op")
        return patch_sync_results(chunks)

    print(
        "patch-waitasync-worker: FAIL — the waitAsync data:-worker polyfill was found "
        "in neither its original nor its patched form. A vended kernel extension likely changed; "
        "re-examine the polyfill and update OLD/NEW.",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
