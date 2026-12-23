# QVAC vcpkg Registry

A [vcpkg](https://vcpkg.io/) custom registry used by QVAC projects. It provides versioned ports for inference, TTS, and supporting libraries, including some packages not available (or not at the versions we need) in the official vcpkg registry.

## What’s in this registry

- **QVAC packages**: `qvac-lib-inference-addon-cpp`, `qvac-lint-cpp`
- **Inference / ML**: `llama-cpp`, `qvac-fabric`, `stable-diffusion-cpp`, `tokenizers-cpp`, `sentencepiece`
- **ggml flavours**: `ggml`
- **Build / runtime deps**: `vcpkg-cmake`, `vcpkg-cmake-config`, `vcpkg-cmake-get-vars`, `abseil`, `cpuinfo`, `opencl`, `opencl-headers`, `protobuf`, `re2`, and others

Exact versions and baselines are defined in `versions/baseline.json`.

The ONNX Runtime stack — `onnxruntime`, `onnx`, and the `eigen3`, `pybind11`, `xnnpack` and `pthreadpool` ports that existed only to pin its dependency versions — was removed once its sole consumer, the `@qvac/onnx` addon, was retired from tetherto/qvac. Manifests naming those ports no longer resolve, whatever baseline they pin; all four supporting ports are available from the official vcpkg registry instead.

### The speech stack

The speech engines (whisper, Parakeet, TTS and audiogen) live in [qvac-fabric-llm.cpp](https://github.com/tetherto/qvac-fabric-llm.cpp) under `engines/speech`, and the QVAC speech addons compile them from that source against the `qvac-fabric` ggml. The `speech-cpp` umbrella port and the `ggml-speech` port were removed once no consumer depended on them, as were the per-engine `whisper-cpp`, `parakeet-cpp`, `tts-cpp` and `audiogen-cpp` ports before them. Manifests naming any of those ports no longer resolve, whatever baseline they pin.

### The diffusion stack: `stable-diffusion-cpp` and `ggml`

The `stable-diffusion-cpp` port builds `engines/diffusion` from
`qvac-fabric` and links it to the registry’s diffusion `ggml` port. Both use
`GGML_MAX_NAME=160`; rebuild consumers together with these libraries because
this setting changes the public tensor layout. MOSS requires an external
`tokenizer.json` passed through `sd_ctx_params_t.tokenizer`.

### The Grid server: `qvac-grid`

`qvac-grid` builds the [QVAC Grid](https://github.com/tetherto/qvac-grid) server and rank worker for Linux x64 and ARM64, with the AOT kernel packages of each GPU target feature, for the `@qvac/grid` npm platform packages. The default features cover every supported GPU of the CPU architecture (`sm90`, `sm103` and `sm120` on x64, `sm121` on ARM64), so one package serves all of them; the port builds Grid once per target. CUDA, LibTorch, NCCL, TVM-FFI and the compile-sidecar Python environment are host inputs located by upstream CMake, not vcpkg ports. LibTorch uses libstdc++, so build it with the stock Linux triplets, not libc++ triplets. The port's `usage` lists the environment variables it reads and the triplet `VCPKG_ENV_PASSTHROUGH` entries that track them in the binary-cache ABI, and Grid's `docs/BUILD.md` describes the reference toolchain.

## Prerequisites

- [vcpkg](https://vcpkg.io/en/docs/getting-started.html) (manifest mode or classic)
- For **manifest mode**: a `vcpkg.json` in your project
- For **classic mode**: a vcpkg installation and use of `vcpkg install` from a vcpkg root

## Setup: use this registry in your project

1. **Use the canonical registry URL**  
   `https://github.com/tetherto/qvac-registry-vcpkg.git`

2. **Configure the registry** in your project so vcpkg can find it.

   **Manifest mode**  
   Add a `vcpkg-configuration.json` next to your project’s `vcpkg.json` (or in your vcpkg root), for example:

   ```json
   {
     "registries": [
       {
         "kind": "git",
         "repository": "https://github.com/tetherto/qvac-registry-vcpkg.git",
         "baseline": "main",
         "packages": [
           "qvac-lib-inference-addon-cpp",
           "qvac-lint-cpp",
           "llama-cpp",
           "qvac-fabric"
         ]
       }
     ]
   }
   ```

   To allow **all** packages from this registry (and still use the official registry for everything else), set:

   ```json
   "packages": ["*"]
   ```

   **Classic mode**  
   Create or edit `vcpkg-configuration.json` in your vcpkg installation root (e.g. `vcpkg_installed` or your clone of vcpkg) with the same `registries` block as above.

3. **Declare dependencies** in your project’s `vcpkg.json` (manifest mode) or install them via the CLI (classic mode), e.g.:

   ```json
   "dependencies": [
     "qvac-lib-inference-addon-cpp",
     "llama-cpp"
   ]
   ```

   Then run your usual vcpkg install/build (e.g. CMake with vcpkg toolchain, or `vcpkg install`).

## Summary

| Step | Action |
|------|--------|
| 1 | Ensure vcpkg is installed and your project uses it (manifest or classic). |
| 2 | Add this registry in `vcpkg-configuration.json` with `kind: "git"`, `repository`: `https://github.com/tetherto/qvac-registry-vcpkg.git`, and a `baseline` (e.g. `main` or a commit/tag). |
| 3 | List needed packages in `"packages"` or use `["*"]` to allow all. |
| 4 | Add the ports you need in your `vcpkg.json` or install them via the vcpkg CLI. |
