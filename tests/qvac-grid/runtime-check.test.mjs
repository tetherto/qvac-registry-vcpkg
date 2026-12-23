import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'
import {
  checkRuntime,
  defaultKernelFamilies,
  kernelFamilies
} from '../../ports/qvac-grid/runtime-check.mjs'

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'grid-runtime-check-'))
  t.after(() => fs.rmSync(root, { recursive: true, force: true }))
  const share = path.join(root, 'dist/share/qvac-grid')
  const bin = path.join(root, 'dist/bin')
  const packages = path.join(root, 'dist/lib/qvac-grid/sm120/test-package')
  fs.mkdirSync(path.join(share, 'tools/aot'), { recursive: true })
  fs.mkdirSync(bin, { recursive: true })
  fs.mkdirSync(packages, { recursive: true })
  fs.writeFileSync(path.join(share, 'tools/aot/triton_compile_sidecar.py'), '')
  fs.writeFileSync(path.join(bin, 'qvac_grid_server'), '')
  fs.writeFileSync(path.join(packages, 'manifest.json'), '{}')
  const metadata = {
    schemaVersion: 3,
    arch: process.arch,
    cudaArchs: ['103a', '120a'],
    cudaVersion: '13.0',
    pythonVersion: '3.12',
    sglangSourceDigest: 'a'.repeat(64),
    distributions: {
      torch: '2.14.1',
      triton: '3.8.0',
      'apache-tvm-ffi': '0.1.11',
      'nvidia-nccl-cu13': '2.30.7',
      'flashinfer-python': '0.7.2',
      'sgl-deep-gemm': '0.2.3.post2',
      tilelang: '0.1.12',
      'nvidia-cutlass-dsl': '4.8.0',
      'flash-attn-4': '4.0.0b37',
      'quack-kernels': '0.6.5',
      'nvidia-mathdx': '25.6.0'
    },
    runtimeLibraries: { 'cute-dsl': 'b'.repeat(64), tilelang: 'c'.repeat(64) },
    defaults: {
      python: '/build/venv/python',
      sglangSource: '/build/sglang',
      ptxas: '/build/cuda/bin/ptxas'
    }
  }
  const file = path.join(share, 'runtime-requirements.json')
  fs.writeFileSync(file, JSON.stringify(metadata))
  const options = { dist: path.join(root, 'dist'), cacheDir: path.join(root, 'cache') }
  const calls = []
  const run = (command, args, config) => {
    calls.push({ command, args, config })
    if (command === 'ldd') return 'libtorch.so => /runtime/libtorch.so'
    if (args[0] !== '-c')
      return command.includes('nvcc') || command.includes('ptxas')
        ? 'Cuda compilation tools, release 13.0, V13.0.88'
        : 'compiler version 1'
    const request = JSON.parse(args[2])
    if (request.kind === 'metadata')
      return JSON.stringify({
        version: '3.12',
        distributions: { ...metadata.distributions, torch: '2.14.1+cu130' }
      })
    if (request.kind === 'cuda')
      return JSON.stringify({ version: '13.0', devices: ['test GPU'], capabilities: [[12, 0]] })
    return JSON.stringify({ ok: true })
  }
  return { options, run, calls, metadata, file }
}

test('all selected prerequisites pass, using actual build defaults and leaving no cache probes', (t) => {
  const f = fixture(t)
  const result = checkRuntime(f.options, f.run)
  assert.equal(result.ok, true, JSON.stringify(result))
  assert.equal(f.calls.find(({ args }) => args[0] === '-c').command, '/build/venv/python')
  assert.deepEqual(fs.readdirSync(f.options.cacheDir), [])
  assert.ok(f.calls.some(({ command }) => command === '/build/cuda/bin/ptxas'))
})

test('missing build metadata fails closed before executing a Python or compiler', (t) => {
  const f = fixture(t)
  fs.unlinkSync(f.file)
  const result = checkRuntime(f.options, f.run)
  assert.equal(result.ok, false)
  assert.match(result.checks.find((check) => !check.ok).error, /metadata is missing/)
  assert.equal(f.calls.length, 0)
})

test('missing FlashInfer CUDA development libraries fail the prerequisite check', (t) => {
  const f = fixture(t)
  const run = (command, args, config) => {
    if (args.includes('-lcublasLt')) throw new Error('cannot find -lcublasLt')
    return f.run(command, args, config)
  }
  const report = checkRuntime(f.options, run)
  assert.equal(report.ok, false)
  assert.match(
    report.checks.find((check) => check.name.startsWith('CUDA compile smoke')).error,
    /cannot find -lcublasLt/
  )
})

test('lockfile local versions are required exactly, while plain version pins accept them', (t) => {
  const f = fixture(t)
  f.metadata.distributions.torch = '2.14.1+cu130'
  fs.writeFileSync(f.file, JSON.stringify(f.metadata))
  assert.equal(checkRuntime(f.options, f.run).ok, true)
  const run = (command, args, config) => {
    const output = f.run(command, args, config)
    if (args[0] === '-c' && JSON.parse(args[2]).kind === 'metadata') {
      const metadata = JSON.parse(output)
      metadata.distributions.torch = '2.14.1+cu128'
      return JSON.stringify(metadata)
    }
    return output
  }
  assert.match(
    checkRuntime(f.options, run).checks.find((check) => check.name === 'distribution torch').error,
    /cu130 required; found .*cu128/
  )
})

test('a missing or wrong Python distribution is reported even if other checks succeed', (t) => {
  const f = fixture(t)
  const run = (command, args, config) => {
    if (args[0] === '-c' && JSON.parse(args[2]).kind === 'metadata') {
      return JSON.stringify({
        version: '3.12',
        distributions: { ...f.metadata.distributions, triton: '3.7.0', 'flashinfer-python': null }
      })
    }
    return f.run(command, args, config)
  }
  const result = checkRuntime(f.options, run)
  assert.equal(result.ok, false)
  assert.match(
    result.checks.find((check) => check.name === 'distribution triton').error,
    /3.8.0 required; found 3.7.0/
  )
  assert.match(
    result.checks.find((check) => check.name === 'distribution flashinfer-python').error,
    /not installed/
  )
})

test('environment overrides select the sidecar Python and source, without shell expansion', (t) => {
  const f = fixture(t)
  const python = '/a path/python; echo ignored'
  checkRuntime(
    {
      ...f.options,
      families: ['triton'],
      env: {
        QVAC_GRID_TRITON_COMPILE_PYTHON: python,
        QVAC_GRID_TRITON_COMPILE_SGLANG_SOURCE: '/runtime/source'
      }
    },
    f.run
  )
  assert.equal(f.calls.find(({ args }) => args[0] === '-c').command, python)
  const request = f.calls
    .map(({ args }) => (args[0] === '-c' ? JSON.parse(args[2]) : null))
    .find((request) => request?.kind === 'source')
  assert.equal(request.source, '/runtime/source')
  assert.equal(request.sha256, 'a'.repeat(64))
})

test('a selected family with no approved runtime digest fails rather than trusting another wheel', (t) => {
  const f = fixture(t)
  f.metadata.runtimeLibraries.tilelang = null
  fs.writeFileSync(f.file, JSON.stringify(f.metadata))
  const result = checkRuntime({ ...f.options, families: ['tilelang'] }, f.run)
  assert.equal(result.ok, false)
  assert.match(
    result.checks.find((check) => check.name === 'tilelang runtime library').error,
    /no approved/
  )
})

test('source mismatch, unavailable CUDA, failed imports and command timeouts remain failures', (t) => {
  const f = fixture(t)
  const run = (command, args, config) => {
    if (args[0] !== '-c') throw new Error('command timed out')
    const request = JSON.parse(args[2])
    if (request.kind !== 'metadata') throw new Error(`${request.kind} probe failed`)
    return f.run(command, args, config)
  }
  const result = checkRuntime(f.options, run)
  assert.equal(result.ok, false)
  assert.match(
    result.checks.find((check) => check.name === 'SGLang kernel sources').error,
    /source probe failed/
  )
  assert.match(
    result.checks.find((check) => check.name === 'CUDA GPU and driver').error,
    /cuda probe failed/
  )
  assert.match(
    result.checks.find((check) => check.name === 'C++ compiler/linker').error,
    /timed out/
  )
})

test('family selection does not demand unrelated compilers, packages or runtime libraries', (t) => {
  const f = fixture(t)
  const result = checkRuntime({ ...f.options, families: ['triton'] }, f.run)
  assert.equal(result.ok, true)
  const names = result.checks.map((check) => check.name)
  assert.ok(!names.includes('CUDA compiler'))
  assert.ok(!names.includes('distribution tilelang'))
  assert.ok(!names.includes('cute-dsl runtime library'))
})

test('unknown families are rejected instead of silently producing a pass', (t) => {
  const f = fixture(t)
  assert.throws(
    () => checkRuntime({ ...f.options, families: ['unknown'] }, f.run),
    /Unknown kernel family/
  )
})

test('compiler version checks cannot hide missing linkers or CUDA development headers', (t) => {
  const f = fixture(t)
  const run = (command, args, config) => {
    if (args.includes('-cubin')) throw new Error('cuda_runtime.h is missing')
    if (args.some((arg) => arg.endsWith('probe.cpp'))) throw new Error('cannot find ld')
    return f.run(command, args, config)
  }
  const result = checkRuntime(f.options, run)
  assert.equal(result.ok, false)
  assert.match(
    result.checks.find((check) => check.name === 'C++ compiler/linker').error,
    /cannot find ld/
  )
  assert.match(
    result.checks.find((check) => check.name.startsWith('CUDA compile smoke')).error,
    /cuda_runtime.h/
  )
})

test('unresolved server libraries fail before they become a launch-time error', (t) => {
  const f = fixture(t)
  const run = (command, args, config) =>
    command === 'ldd' ? 'libnccl.so.2 => not found' : f.run(command, args, config)
  const result = checkRuntime(f.options, run)
  assert.equal(result.ok, false)
  assert.match(
    result.checks.find((check) => check.name === 'server shared libraries').error,
    /libnccl\.so\.2/
  )
})

test('a GPU architecture mismatch is reported against the packaged build targets', (t) => {
  const f = fixture(t)
  const run = (command, args, config) => {
    if (args[0] === '-c' && JSON.parse(args[2]).kind === 'cuda') {
      return JSON.stringify({ version: '13.0', devices: ['H100'], capabilities: [[9, 0]] })
    }
    return f.run(command, args, config)
  }
  const result = checkRuntime(f.options, run)
  assert.equal(result.ok, false)
  assert.match(
    result.checks.find((check) => check.name === 'CUDA build compatibility').error,
    /targets 103a, 120a; detected CUDA capabilities 90/
  )
})

test('a server-only package without deployment kernels is not runtime-ready', (t) => {
  const f = fixture(t)
  fs.rmSync(path.join(f.options.dist, 'lib/qvac-grid'), { recursive: true })
  const result = checkRuntime(f.options, f.run)
  assert.equal(result.ok, false)
  assert.match(
    result.checks.find((check) => check.name === 'kernel packages').error,
    /No Grid kernel package/
  )
})

test('the default families leave TileLang out on arm64, where Grid loads no TileLang modules', (t) => {
  const f = fixture(t)
  const arm64 = process.arch === 'arm64'
  if (arm64) {
    f.metadata.runtimeLibraries.tilelang = null
    fs.writeFileSync(f.file, JSON.stringify(f.metadata))
  }
  const result = checkRuntime(f.options, f.run)
  const expected = arm64 ? kernelFamilies.filter((family) => family !== 'tilelang') : kernelFamilies
  assert.deepEqual(defaultKernelFamilies, expected)
  assert.deepEqual(result.families, expected)
  assert.equal(result.ok, true)
  const names = result.checks.map((check) => check.name)
  assert.equal(names.includes('tilelang runtime library'), !arm64)
})
