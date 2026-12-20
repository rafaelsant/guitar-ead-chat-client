# Third-party audio files

`rnnoise_worklet.js`, `rnnoise.wasm` and `rnnoise_simd.wasm` are copied unchanged
(apart from removing the source-map comment) from
[@sapphi-red/web-noise-suppressor](https://github.com/sapphi-red/web-noise-suppressor)
v0.4.2 (MIT). They bundle [shiguredo/rnnoise-wasm](https://github.com/shiguredo/rnnoise-wasm)
(Apache-2.0), a WebAssembly build of [xiph/rnnoise](https://github.com/xiph/rnnoise) (BSD-3-Clause).

To update: `npm pack @sapphi-red/web-noise-suppressor` and copy
`dist/rnnoise/workletProcessor.js`, `dist/rnnoise.wasm` and `dist/rnnoise_simd.wasm`.
