// kernel-boot-diagnostics.mjs — what a probe prints when its kernel wait
// times out (docs/ci-flakiness.md, Family 11).
//
// The editor iframe runs Public/jl-kernel-diagnostics.js. It postMessages
// `{ ck: "kernel-diag", kind, source, message }` to window.parent, which is
// the page that embeds the editor (the notebook page or the workbench). The
// init script here keeps those messages in `window.__ckKernelDiag` on that
// page. Several checks install the same buffer themselves; the guard below
// leaves theirs in place, so no message is counted twice.
//
// The console listener is on the browser context, so it receives the
// messages of every page, every frame and every dedicated worker (the xeus
// kernel runs in one). Playwright does not name the frame of a console
// message, so each line carries its source: the worker URL, or the URL of
// the script that logged it.
//
// Diagnostics only: nothing here waits, retries or changes a verdict. A
// check calls `report(page, why)` on the failure path of a kernel wait, and
// then fails exactly as it did before.

const CONSOLE_KEEP = 400;
const TEXT_MAX = 600;
// A frozen frame never answers an evaluate, so each read has a deadline:
// the report must not turn a timeout into a hang.
const READ_MS = 5_000;

function withDeadline(promise, ms) {
  let timer;
  const deadline = new Promise((resolve) => { timer = setTimeout(() => resolve("timeout"), ms); });
  return Promise.race([promise, deadline]).finally(() => clearTimeout(timer));
}

function sourceOf(msg) {
  try {
    const worker = msg.worker();
    if (worker) return `worker ${pathOf(worker.url())}`;
  } catch (_) { /* older Playwright: no worker() */ }
  try {
    const loc = msg.location();
    if (loc && loc.url) return `${pathOf(loc.url)}:${loc.lineNumber}`;
  } catch (_) { /* no location */ }
  return "?";
}

function pathOf(url) {
  try {
    const u = new URL(url);
    return u.pathname;
  } catch (_) {
    return String(url).slice(0, 200);
  }
}

/// One line for a kernel-diag event. `shell_assets` carries hundreds of
/// resource timings, so only its size is printed.
export function formatDiagEvent(d) {
  if (!d || typeof d !== "object") return String(d);
  if (d.kind === "shell_assets") {
    const n = Array.isArray(d.entries) ? d.entries.length : 0;
    return `shell_assets (${n} entries)`;
  }
  const msg = d.message != null ? `: ${String(d.message).slice(0, TEXT_MAX)}` : "";
  return `${d.kind} ${d.source}${msg}`;
}

/// Installs the kernel-diag buffer and the console buffer on `context`.
/// Call it after the check's own init scripts and before the first page.
export async function recordKernelBoot(context) {
  await context.addInitScript(() => {
    try {
      if (window.__ckKernelDiag) return;
      window.__ckKernelDiag = [];
      window.addEventListener("message", (e) => {
        const d = e && e.data;
        if (d && d.ck === "kernel-diag") {
          window.__ckKernelDiag.push(d.kind === "shell_assets"
            ? { kind: d.kind, entries: d.entries }
            : { kind: d.kind, source: d.source, message: d.message });
        }
      });
    } catch (_) { /* never break the page */ }
  });

  const started = Date.now();
  const lines = [];
  let dropped = 0;
  context.on("console", (msg) => {
    try {
      const at = ((Date.now() - started) / 1000).toFixed(1);
      const text = msg.text().replace(/\s+/g, " ").slice(0, TEXT_MAX);
      lines.push(`+${at}s [${msg.type()}] (${sourceOf(msg)}) ${text}`);
      if (lines.length > CONSOLE_KEEP) { lines.shift(); dropped += 1; }
    } catch (_) { /* keep listening */ }
  });

  const recorder = {
    /// Awaits a kernel wait that throws on timeout. On a throw it prints
    /// the report, then throws the same error.
    async guard(page, wait) {
      try {
        return await wait;
      } catch (e) {
        await recorder.report(page, (e && e.message) || String(e));
        throw e;
      }
    },

    /// Prints the kernel-diag events of every frame of `page` that has any,
    /// then the buffered console lines. Never throws. The frames are read
    /// in parallel, so the report waits at most READ_MS for them.
    async report(page, why = "kernel wait timed out") {
      const out = [`--- kernel-boot diagnostics (${why}) ---`];
      let frames = [];
      try { frames = page.frames(); } catch (_) { /* page closed */ }
      const reads = await Promise.all(frames.map(async (frame) => {
        try {
          return { frame, events: await withDeadline(frame.evaluate(() => window.__ckKernelDiag || null), READ_MS) };
        } catch (_) {
          return { frame, events: null };
        }
      }));
      let any = false;
      for (const { frame, events } of reads) {
        let where = "?";
        try { where = pathOf(frame.url()); } catch (_) { /* detached */ }
        if (events === "timeout") {
          out.push(`kernel-diag events in ${where}: the frame did not answer in ${READ_MS} ms`);
          continue;
        }
        if (!Array.isArray(events) || events.length === 0) continue;
        any = true;
        out.push(`kernel-diag events in ${where} (${events.length}):`);
        for (const d of events) out.push(`  ${formatDiagEvent(d)}`);
      }
      if (!any) out.push("kernel-diag events: none in any frame (the editor collector never posted)");
      const more = dropped > 0 ? `, the first ${dropped} dropped` : "";
      out.push(`console of the page, its frames and workers (${lines.length} lines${more}):`);
      for (const l of lines) out.push(`  ${l}`);
      out.push("--- end kernel-boot diagnostics ---");
      console.log(out.join("\n"));
    },
  };
  return recorder;
}
