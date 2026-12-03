### Fixed

- **The graded-toast browser probe no longer reads an empty caption.** The toast fills its text one frame after it shows. The probe now waits for the caption before it reads the toast. The scheduled `browser-probes` run of 2026-12-02 failed on this race.
