### Fixed

- **The weekly ZAP baseline scan has time to build the server.** The cold Docker build now takes about 29 minutes, and the job limit of 30 minutes cancelled the 2026-11-30 run before the scan started. The limit is now 50 minutes.
