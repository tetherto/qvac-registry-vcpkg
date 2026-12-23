import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

export const kernelFamilies = ['triton', 'flashinfer', 'deep-gemm', 'tilelang', 'cute-dsl']
// Grid loads TileLang modules only on x86_64 (include/qvac_grid/kernels/tilelang_runtime.h
// pins no other wheel), so arm64 checks the other families by default. Asking for
// tilelang there still reports that no runtime library is approved.
export const defaultKernelFamilies =
  process.arch === 'arm64'
    ? kernelFamilies.filter((family) => family !== 'tilelang')
    : kernelFamilies
const familyDistributions = {
  triton: [], // Every sidecar starts with Triton, including other kernel families.
  flashinfer: ['flashinfer-python'],
  'deep-gemm': ['sgl-deep-gemm'],
  tilelang: ['tilelang', 'flashinfer-python'],
  'cute-dsl': [
    'flashinfer-python',
    'nvidia-cutlass-dsl',
    'flash-attn-4',
    'quack-kernels',
    'nvidia-mathdx'
  ]
}
const imports = {
  torch: 'torch',
  triton: 'triton',
  'apache-tvm-ffi': 'tvm_ffi',
  'flashinfer-python': 'flashinfer',
  tilelang: 'tilelang',
  'nvidia-cutlass-dsl': 'cutlass.cute'
}

function findNamedFiles(root, basename) {
  const found = []
  const pending = [root]
  while (pending.length) {
    const directory = pending.pop()
    if (!fs.statSync(directory, { throwIfNoEntry: false })?.isDirectory()) continue
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      const file = path.join(directory, entry.name)
      if (entry.isDirectory()) pending.push(file)
      else if (entry.isFile() && entry.name === basename) found.push(file)
    }
  }
  return found
}

function cudaMajorMinor(version) {
  return String(version ?? '').match(/\d+\.\d+/)?.[0]
}

function cudaCapability(arch) {
  return String(arch ?? '')
    .replace(/^sm_?/, '')
    .replace(/a$/, '')
}

// Python is the sidecar's dependency boundary; metadata alone cannot detect
// broken native imports, unavailable CUDA drivers, or substituted runtime libs.
const pythonProbe = String.raw`
import ctypes, hashlib, importlib, importlib.metadata as m, json, pathlib, sys
request = json.loads(sys.argv[1])
kind = request['kind']
if kind == 'metadata':
    versions = {}
    for name in request['names']:
        try: versions[name] = m.version(name)
        except m.PackageNotFoundError: versions[name] = None
    result = {'version': '.'.join(map(str, sys.version_info[:2])), 'distributions': versions}
elif kind == 'import':
    importlib.import_module(request['module'])
    result = {'ok': True}
elif kind == 'cuda':
    import torch
    if not torch.cuda.is_available(): raise RuntimeError('PyTorch cannot use a CUDA GPU; check the NVIDIA driver and device access')
    torch.cuda.init()
    result = {'version': torch.version.cuda, 'devices': [torch.cuda.get_device_name(i) for i in range(torch.cuda.device_count())], 'capabilities': [list(torch.cuda.get_device_capability(i)) for i in range(torch.cuda.device_count())]}
elif kind == 'library':
    distribution = m.distribution(request['distribution'])
    files = [distribution.locate_file(p) for p in distribution.files or [] if str(p).endswith(request['suffix'])]
    file = pathlib.Path(request['override']) if request.get('override') else (files[0] if len(files) == 1 else None)
    if file is None: raise RuntimeError('Cannot locate ' + request['suffix'] + ' in the installed distribution')
    digest = hashlib.sha256(file.read_bytes()).hexdigest()
    if digest != request['sha256']: raise RuntimeError(str(file) + ' has SHA-256 ' + digest + ', expected ' + request['sha256'])
    ctypes.CDLL(str(file), mode=ctypes.RTLD_GLOBAL)
    result = {'path': str(file), 'sha256': digest}
elif kind == 'source':
    sys.path.insert(0, request['tools'])
    import triton_compile_sidecar as sidecar
    digest = sidecar.upstream_source_digest(pathlib.Path(request['source']))
    if digest != request['sha256']: raise RuntimeError('SGLang kernel sources differ from the patched source used to build this package')
    result = {'sha256': digest}
elif kind == 'headers':
    distribution = m.distribution(request['distribution'])
    paths = [distribution.locate_file(p) for p in distribution.files or [] if str(p).endswith(request['suffix'])]
    if not paths: raise RuntimeError('Installed distribution is missing ' + request['suffix'])
    result = {'path': str(paths[0])}
else: raise RuntimeError('Unknown probe ' + kind)
print(json.dumps(result))
`

function execute(command, args, { env, timeout }) {
  const result = spawnSync(command, args, {
    env,
    timeout,
    encoding: 'utf8',
    maxBuffer: 2 * 1024 * 1024,
    shell: false
  })
  if (result.error) throw result.error
  if (result.status !== 0) {
    throw new Error(
      (result.stderr || result.stdout || `exited with ${result.status}`).trim().slice(-2000)
    )
  }
  return result.stdout.trim()
}

/** Check prerequisites, without installing packages or compiling model kernels. */
export function checkRuntime(options = {}, run = execute) {
  const env = { ...process.env, ...options.env }
  const timeout = options.timeout ?? 30_000
  const families = options.families ?? defaultKernelFamilies
  const checks = []
  const add = (name, action) => {
    try {
      const detail = action()
      checks.push({ name, ok: true, detail })
      return detail
    } catch (error) {
      checks.push({ name, ok: false, error: error.message })
      return null
    }
  }
  for (const family of families) {
    if (!kernelFamilies.includes(family)) throw new Error(`Unknown kernel family: ${family}`)
  }
  const report = () => ({ ok: checks.every((check) => check.ok), families, checks })
  const dist = add('platform package', () => {
    if (process.platform !== 'linux' || !['x64', 'arm64'].includes(process.arch)) {
      throw new Error('Grid runtime compilation requires glibc Linux x64 or arm64')
    }
    if (!process.report.getReport().header.glibcVersionRuntime) {
      throw new Error('Grid platform packages require glibc; musl Linux is unsupported')
    }
    return options.dist ?? path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
  })
  if (!dist) return report()
  const share = path.join(dist, 'share/qvac-grid')
  const metadata = add('build requirements', () => {
    const file = path.join(share, 'runtime-requirements.json')
    if (!fs.existsSync(file))
      throw new Error(
        'Runtime metadata is missing. Rebuild/reinstall the matching Grid platform package.'
      )
    const data = JSON.parse(fs.readFileSync(file, 'utf8'))
    if (
      data.schemaVersion !== 3 ||
      data.arch !== process.arch ||
      !Array.isArray(data.cudaArchs) ||
      !data.cudaArchs.length ||
      !data.cudaVersion ||
      !data.sglangSourceDigest ||
      !data.distributions
    ) {
      throw new Error('Invalid or incompatible Grid runtime metadata')
    }
    return data
  })
  if (!metadata) return report()
  add('server shared libraries', () => {
    const server = path.join(dist, 'bin/qvac_grid_server')
    if (!fs.existsSync(server)) throw new Error(`Grid server is missing: ${server}`)
    const dependencies = run('ldd', [server], { env, timeout })
    const missing = dependencies
      .split('\n')
      .filter((line) => line.includes('not found'))
      .map((line) => line.trim())
    if (missing.length) {
      throw new Error(`Grid server has unresolved shared libraries: ${missing.join(', ')}`)
    }
    return 'All server shared libraries resolve'
  })
  add('kernel packages', () => {
    const root = path.join(dist, 'lib/qvac-grid')
    const manifests = findNamedFiles(root, 'manifest.json')
    if (!manifests.length) {
      throw new Error('No Grid kernel package is installed; reinstall the Grid platform package')
    }
    return manifests.map((file) => path.relative(root, file))
  })
  const defaults = metadata.defaults ?? {}
  const python =
    options.python ?? env.QVAC_GRID_TRITON_COMPILE_PYTHON ?? defaults.python ?? 'python3'
  const source =
    options.sglangSource ?? env.QVAC_GRID_TRITON_COMPILE_SGLANG_SOURCE ?? defaults.sglangSource
  const sidecar =
    env.QVAC_GRID_TRITON_COMPILE_SCRIPT ?? path.join(share, 'tools/aot/triton_compile_sidecar.py')
  const probe = (request) => {
    const stdout = run(python, ['-c', pythonProbe, JSON.stringify(request)], { env, timeout })
    return JSON.parse(stdout.split('\n').at(-1))
  }
  const names = [
    ...new Set([
      'torch',
      'triton',
      'apache-tvm-ffi',
      'nvidia-nccl-cu13',
      ...families.flatMap((family) => familyDistributions[family])
    ])
  ]
  const installed = add('Python environment', () => {
    const result = probe({ kind: 'metadata', names })
    if (result.version !== metadata.pythonVersion) {
      throw new Error(
        `Python ${result.version} found; this build uses ${metadata.pythonVersion}. Select it with --python or QVAC_GRID_TRITON_COMPILE_PYTHON.`
      )
    }
    return result
  })
  if (!installed) return report()
  for (const name of names) {
    const valid = add(`distribution ${name}`, () => {
      const expected = metadata.distributions[name]
      if (!expected) throw new Error(`No version pin for ${name} in build metadata`)
      const actual = installed.distributions[name]
      const version = expected.includes('+') ? actual : actual?.split('+')[0]
      if (version !== expected) {
        throw new Error(
          `${name}==${expected} required; found ${actual ?? 'not installed'} in ${python}`
        )
      }
      return actual
    })
    if (valid && imports[name])
      add(`import ${imports[name]}`, () => probe({ kind: 'import', module: imports[name] }))
  }
  const gpu = add('CUDA GPU and driver', () => probe({ kind: 'cuda' }))
  if (gpu) {
    add('CUDA build compatibility', () => {
      const expectedVersion = cudaMajorMinor(metadata.cudaVersion)
      if (expectedVersion && cudaMajorMinor(gpu.version) !== expectedVersion) {
        throw new Error(
          `PyTorch CUDA ${gpu.version} does not match build CUDA ${metadata.cudaVersion}`
        )
      }
      const capabilities = (gpu.capabilities ?? []).map((item) => item.join(''))
      const cudaArchs = metadata.cudaArchs.filter((arch) =>
        capabilities.includes(cudaCapability(arch))
      )
      if (!cudaArchs.length) {
        throw new Error(
          `Grid targets ${metadata.cudaArchs.join(', ')}; detected CUDA capabilities ${capabilities.join(', ') || 'none'}`
        )
      }
      return { cudaVersion: gpu.version, cudaArchs, capabilities }
    })
  }
  const compilerCommands = new Set()
  for (const family of families) {
    if (family === 'triton') continue
    let command = env.CUDACXX
    if (!command && family === 'deep-gemm') {
      const ptxas = defaults.ptxas || env.TRITON_PTXAS_BLACKWELL_PATH || env.TRITON_PTXAS_PATH
      const sibling = ptxas && path.join(path.dirname(ptxas), 'nvcc')
      if (sibling && fs.existsSync(sibling)) command = sibling
    }
    if (!command && family !== 'tilelang' && family !== 'deep-gemm' && env.CUDA_HOME) {
      command = path.join(env.CUDA_HOME, 'bin/nvcc')
    }
    compilerCommands.add(command || 'nvcc')
  }
  const cudaCompilers = [...compilerCommands]
    .map((command) =>
      add(compilerCommands.size === 1 ? 'CUDA compiler' : `CUDA compiler ${command}`, () => {
        const text = run(command, ['--version'], { env, timeout })
        const version = text.match(/release (\d+\.\d+)/)?.[1]
        if (!version)
          throw new Error(
            'Cannot identify nvcc version; set CUDACXX to the CUDA compiler executable'
          )
        const expectedVersion = cudaMajorMinor(metadata.cudaVersion) || cudaMajorMinor(gpu?.version)
        if (expectedVersion && version !== expectedVersion) {
          throw new Error(`nvcc ${version} does not match build CUDA ${expectedVersion}`)
        }
        return { command, version }
      })
    )
    .filter(Boolean)
  add('C++ compiler/linker', () => {
    const compiler = env.CXX || 'c++'
    const version = run(compiler, ['--version'], { env, timeout }).split('\n')[0]
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'grid-cxx-check-'))
    try {
      const source = path.join(scratch, 'probe.cpp')
      const output = path.join(scratch, 'probe')
      fs.writeFileSync(source, 'int main() { return 0; }\n')
      run(compiler, [source, '-o', output], { env, timeout })
      run(output, [], { env, timeout })
    } finally {
      fs.rmSync(scratch, { recursive: true, force: true })
    }
    return version
  })
  for (const cudaCompiler of cudaCompilers)
    add(`CUDA compile smoke ${cudaCompiler.command}`, () => {
      const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'grid-cuda-check-'))
      try {
        const source = path.join(scratch, 'probe.cu')
        fs.writeFileSync(source, 'extern "C" __global__ void qvac_grid_probe() {}\n')
        const args = ['-cubin', source, '-o', path.join(scratch, 'probe.cubin')]
        for (const capability of gpu?.capabilities ?? []) {
          const sm = capability.join('')
          run(cudaCompiler.command, [...args, '-arch=sm_' + sm], { env, timeout })
        }
        if (!gpu?.capabilities?.length) run(cudaCompiler.command, args, { env, timeout })
        if (families.includes('flashinfer')) {
          // FlashInfer GEMM links these toolkit libraries at runtime. A cubin
          // probe alone cannot detect missing development linker symlinks.
          fs.writeFileSync(
            source,
            '#include <cublas_v2.h>\n#include <cublasLt.h>\nint main() { cublasHandle_t h; cublasLtHandle_t l; return int(cublasCreate(&h)) + int(cublasLtCreate(&l)); }\n'
          )
          const root = env.CUDA_HOME || defaults.cudaRoot
          const libraries = root ? [`-L${root}/lib64`, `-L${root}/lib64/stubs`] : []
          run(
            cudaCompiler.command,
            [
              source,
              '-o',
              path.join(scratch, 'link-probe'),
              ...libraries,
              '-lcudart',
              '-lcuda',
              '-lcublas',
              '-lcublasLt'
            ],
            { env, timeout }
          )
        }
        return families.includes('flashinfer')
          ? 'Compiled a probe CUDA kernel and linked FlashInfer CUDA development libraries'
          : 'Compiled a probe CUDA kernel; no model kernels were compiled or executed'
      } finally {
        fs.rmSync(scratch, { recursive: true, force: true })
      }
    })
  add('ptxas', () => {
    const command = defaults.ptxas || env.TRITON_PTXAS_BLACKWELL_PATH || 'ptxas'
    const output = run(command, ['--version'], { env, timeout })
    const version = output.match(/release (\d+\.\d+)/)?.[1]
    const expectedVersion = cudaMajorMinor(metadata.cudaVersion)
    if (!version) throw new Error(`Cannot identify ptxas CUDA version from ${command}`)
    if (expectedVersion && version !== expectedVersion) {
      throw new Error(`ptxas ${version} does not match build CUDA ${expectedVersion}`)
    }
    return { command, version }
  })
  add('LibTorch headers', () =>
    probe({ kind: 'headers', distribution: 'torch', suffix: 'include/torch/extension.h' })
  )
  if (families.includes('deep-gemm')) {
    add('DeepGEMM headers', () =>
      probe({
        kind: 'headers',
        distribution: 'sgl-deep-gemm',
        suffix: 'include/deep_gemm/common/compile.cuh'
      })
    )
  }
  for (const [family, distribution, suffix] of [
    [
      'cute-dsl',
      'nvidia-cutlass-dsl-libs-cu13',
      'nvidia_cutlass_dsl/cu13/lib/libcute_dsl_runtime.so'
    ],
    ['tilelang', 'tilelang', 'lib/libtvm_runtime.so']
  ]) {
    if (!families.includes(family)) continue
    add(`${family} runtime library`, () => {
      const sha256 = metadata.runtimeLibraries?.[family]
      if (!sha256)
        throw new Error(
          `This Grid build has no approved ${family} runtime library for ${process.arch}`
        )
      return probe({
        kind: 'library',
        distribution,
        suffix,
        sha256,
        override: family === 'cute-dsl' ? env.QVAC_GRID_CUTE_DSL_RUNTIME : undefined
      })
    })
  }
  add('SGLang kernel sources', () => {
    if (!source)
      throw new Error(
        'Set --sglang-source or QVAC_GRID_TRITON_COMPILE_SGLANG_SOURCE to the matching patched SGLang tree'
      )
    if (!fs.existsSync(sidecar)) throw new Error(`Compile sidecar is missing: ${sidecar}`)
    return probe({
      kind: 'source',
      tools: path.dirname(sidecar),
      source,
      sha256: metadata.sglangSourceDigest
    })
  })
  add('compile cache writable', () => {
    const cache =
      options.cacheDir ??
      env.QVAC_GRID_TRITON_COMPILE_CACHE_DIR ??
      path.join(
        env.XDG_CACHE_HOME || path.join(env.HOME || os.homedir(), '.cache'),
        'qvac-grid/triton-compile'
      )
    fs.mkdirSync(cache, { recursive: true })
    const scratch = fs.mkdtempSync(path.join(cache, '.grid-check-'))
    try {
      fs.writeFileSync(path.join(scratch, 'probe'), 'ok')
    } finally {
      fs.rmSync(scratch, { recursive: true, force: true })
    }
    return cache
  })
  return report()
}
