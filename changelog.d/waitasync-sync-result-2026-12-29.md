### Fixed

- **The editor kernel no longer stalls at "starting" when a native `Atomics.waitAsync` answers at once (#3437).** On Chromium and Firefox, the xeus extension's wait helper could get a result without a promise when the kernel worker answered first, and the boot failed with `S(...).value.then is not a function`. A build patch now treats that result as already resolved. The xeus chunk cache-buster moves to `ck2`, so each browser fetches the patched chunks once.
