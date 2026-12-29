### Changed

- **swift-syntax pin in `wasm/` updated.** swift-syntax moves from 603.0.2 to 604.0.0. Only the BridgeJS code generator and the BridgeJS macros of JavaScriptKit use it, at build time on the host. The bridge code that the generator writes is byte-identical with both versions (#3306).
