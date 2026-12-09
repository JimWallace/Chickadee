// The kernel-wait timeout report of the editor smoke probes
// (Tools/editor-smoke-test/kernel-boot-diagnostics.mjs, docs/ci-flakiness.md
// Family 11). It runs with fake Playwright objects: the report must print the
// kernel-diag events and the console lines, and must never throw or hang.

import { test } from "node:test";
import assert from "node:assert/strict";
import { recordKernelBoot, formatDiagEvent } from "../../Tools/editor-smoke-test/kernel-boot-diagnostics.mjs";

function fakeContext() {
  const listeners = {};
  return {
    initScripts: 0,
    async addInitScript() { this.initScripts += 1; },
    on(event, fn) { (listeners[event] ||= []).push(fn); },
    emit(event, arg) { for (const fn of listeners[event] || []) fn(arg); },
  };
}

function consoleMessage(text, { type = "log", url = "http://h/jupyterlite/notebooks/x.js", worker = null } = {}) {
  return {
    text: () => text,
    type: () => type,
    worker: () => (worker ? { url: () => worker } : null),
    location: () => ({ url, lineNumber: 7, columnNumber: 1 }),
  };
}

function frame(url, evaluate) {
  return { url: () => url, evaluate };
}

async function captureLog(fn) {
  const lines = [];
  const original = console.log;
  console.log = (...args) => lines.push(args.join(" "));
  try { await fn(); } finally { console.log = original; }
  return lines.join("\n");
}

test("formatDiagEvent prints the kind, the source and the message, and only the size of shell_assets", () => {
  assert.equal(formatDiagEvent({ kind: "kernel_phase", source: "app_ready" }), "kernel_phase app_ready");
  assert.equal(formatDiagEvent({ kind: "kernel_error", source: "boot_stalled", message: "coi=1" }),
    "kernel_error boot_stalled: coi=1");
  assert.equal(formatDiagEvent({ kind: "shell_assets", entries: [{}, {}, {}] }), "shell_assets (3 entries)");
});

test("the report prints the kernel-diag events of the embedding page and the worker console", async () => {
  const context = fakeContext();
  const rec = await recordKernelBoot(context);
  assert.equal(context.initScripts, 1);
  context.emit("console", consoleMessage("unpacking packages", { worker: "http://h/jupyterlite/xeus/worker.js" }));
  context.emit("console", consoleMessage("Kernel status unknown", { type: "warning" }));
  const page = {
    frames: () => [
      frame("http://h/testsetups/1/notebook", async () => [
        { kind: "kernel_phase", source: "boot_start" },
        { kind: "kernel_phase", source: "kernel_starting" },
      ]),
      frame("http://h/jupyterlite/notebooks/index.html", async () => []),
    ],
  };
  const out = await captureLog(() => rec.report(page));
  assert.match(out, /kernel-boot diagnostics \(kernel wait timed out\)/);
  assert.match(out, /kernel-diag events in \/testsetups\/1\/notebook \(2\):/);
  assert.match(out, /kernel_phase kernel_starting/);
  assert.doesNotMatch(out, /\/jupyterlite\/notebooks\/index\.html \(/);
  assert.match(out, /\[log\] \(worker \/jupyterlite\/xeus\/worker\.js\) unpacking packages/);
  assert.match(out, /\[warning\] \(\/jupyterlite\/notebooks\/x\.js:7\) Kernel status unknown/);
});

test("the report survives a closed frame and says when no frame has events", async () => {
  const rec = await recordKernelBoot(fakeContext());
  const page = { frames: () => [frame("http://h/p", async () => { throw new Error("Target closed"); })] };
  const out = await captureLog(() => rec.report(page));
  assert.match(out, /kernel-diag events: none in any frame/);
  assert.match(out, /end kernel-boot diagnostics/);
});

test("guard prints the report and throws the same error", async () => {
  const rec = await recordKernelBoot(fakeContext());
  const page = { frames: () => [] };
  const err = new Error("timed out: ck:kernel idle");
  let thrown;
  const out = await captureLog(async () => {
    try { await rec.guard(page, Promise.reject(err)); } catch (e) { thrown = e; }
  });
  assert.equal(thrown, err);
  assert.match(out, /kernel-boot diagnostics \(timed out: ck:kernel idle\)/);
  assert.equal(await rec.guard(page, Promise.resolve(42)), 42);
});

test("the report does not wait for ever on a frozen frame", async () => {
  const rec = await recordKernelBoot(fakeContext());
  const page = { frames: () => [frame("http://h/frozen", () => new Promise(() => {}))] };
  const out = await captureLog(() => rec.report(page));
  assert.match(out, /kernel-diag events in \/frozen: the frame did not answer in 5000 ms/);
});
