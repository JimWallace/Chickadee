### Changed

- **The browser runner wasm builds on JavaScriptKit 0.64.0.** The `wasm/` pin moves from 0.63.0 to 0.64.0. In 0.64.0, `JSObject` is no longer `Hashable`, and the object heap no longer deduplicates references; the bridge source (`wasm/Sources/`) uses neither. The re-vendor job rebuilds `Public/runner-wasm/` after the merge, so this change ships in the next minor.
