import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import test from 'node:test'

const module = fileURLToPath(
  new URL('../../ports/qvac-grid/runtime-requirements.cmake', import.meta.url)
)

function readPins(t, text) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'grid-requirements-'))
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }))
  fs.writeFileSync(path.join(dir, 'requirements.txt'), text)
  const script = path.join(dir, 'read.cmake')
  fs.writeFileSync(
    script,
    `
include([==[${module}]==])
qvac_grid_read_runtime_distributions([==[${dir}/requirements.txt]==] pins)
file(WRITE [==[${dir}/pins.json]==] "{\n\${pins}\n}")
`
  )
  const result = spawnSync('cmake', ['-P', script], { encoding: 'utf8' })
  assert.equal(result.status, 0, result.stderr)
  return JSON.parse(fs.readFileSync(path.join(dir, 'pins.json')))
}

test('hashed lockfile pins survive continuation lines, extras and local versions', (t) => {
  const pins = readPins(
    t,
    [
      '--index-url https://example.invalid/simple',
      'annotated-doc==0.0.5 \\',
      '    --hash=sha256:abc \\',
      '    --hash=sha256:def',
      'torch==2.14.1+cu130 \\',
      '    --hash=sha256:abc',
      'nvidia-cutlass-dsl[cu13]==4.8.0 \\',
      '    --hash=sha256:def',
      'flashinfer_python[cu13]==0.7.2 \\',
      '    --hash=sha256:abc',
      'triton==3.8.0 \\',
      '    --hash=sha256:def'
    ].join('\r\n')
  )
  assert.deepEqual(pins, {
    'annotated-doc': '0.0.5',
    torch: '2.14.1+cu130',
    'nvidia-cutlass-dsl': '4.8.0',
    'flashinfer-python': '0.7.2',
    triton: '3.8.0'
  })
})

test('plain requirements retain every pin and normalize distribution names', (t) => {
  assert.deepEqual(
    readPins(t, '# comment\nTorch==2.14.1\napache_tvm_ffi==0.1.11\ntriton==3.8.0\n'),
    {
      torch: '2.14.1',
      'apache-tvm-ffi': '0.1.11',
      triton: '3.8.0'
    }
  )
})
