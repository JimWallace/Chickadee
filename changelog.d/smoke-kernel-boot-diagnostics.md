### Changed

- **Editor smoke probes: kernel-boot report on a kernel-wait timeout.** When a probe in `Tools/editor-smoke-test/` waits for the kernel to reach idle and the wait expires, it now prints the `kernel_phase` and `kernel_error` events that the editor posted (`window.__ckKernelDiag`) and the console lines of the page, its frames and the kernel worker. The shared helper is `kernel-boot-diagnostics.mjs`. No timeout, retry or verdict changed. This collects the data that `docs/ci-flakiness.md` Family 11 needs, and the Family 11 entry now says where to read it.
