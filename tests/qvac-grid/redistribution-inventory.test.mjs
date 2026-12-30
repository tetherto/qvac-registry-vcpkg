import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const script = fileURLToPath(new URL('../../ports/qvac-grid/redistribution.py', import.meta.url))
const python = process.env.PYTHON || 'python3'
const kernel = 'libqvac_grid_hyperconnection_bf16_h2560_sm90a.so'

function write(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true })
  fs.writeFileSync(file, text)
}

// A minimal Grid source and installed tree with one reviewed SM90 package.
function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'grid-inventory-'))
  t.after(() => fs.rmSync(root, { recursive: true, force: true }))
  const source = path.join(root, 'source')
  const dist = path.join(root, 'dist')
  const supplement = path.join(root, 'supplement')
  write(
    path.join(source, 'tools/aot/license_inventory.py'),
    'LICENSES = {"apache": ("Apache-2.0", "apache.txt")}\n' +
      'def classify(name):\n    return name, ["apache"]\n'
  )
  const bytes = Buffer.from('reviewed kernel\n')
  const record = {
    file: kernel,
    bytes: bytes.length,
    sha256: createHash('sha256').update(bytes).digest('hex'),
    provenance: { producer: 'fixture' }
  }
  write(
    path.join(source, 'kernels/packages/sm90/qwen4_exp/manifest.json'),
    JSON.stringify({ kernels: [{ file: kernel }] })
  )
  write(
    path.join(dist, 'lib/qvac-grid/sm90/qwen4_exp/manifest.json'),
    JSON.stringify({ kernels: [record] })
  )
  write(path.join(dist, 'lib/qvac-grid/sm90/qwen4_exp', kernel), bytes)
  write(
    path.join(source, 'kernels/specs/tvm_ffi_modules.json'),
    JSON.stringify({
      modules: [{ output: 'libqvac_grid_qsa_indexer_bf16_h128_neox', targets: ['sm90', 'sm121'] }]
    })
  )
  write(path.join(source, 'kernels/licenses/apache.txt'), 'license\n')
  write(path.join(dist, 'share/qvac-grid/kernels/licenses/apache.txt'), 'license\n')
  for (const name of ['NOTICE.txt', 'cppzmq.txt', 'GPL-3.0.txt', 'LGPL-3.0.txt']) {
    write(path.join(supplement, name), `${name}\n`)
    write(path.join(dist, 'share/qvac-grid/distribution', name), `${name}\n`)
  }
  // Move the package's kernel into the target's shared store, as Grid's
  // package_layout.py does for a kernel several packages list.
  const share = () => {
    const shared = path.join(dist, 'lib/qvac-grid/sm90/_shared', record.sha256, kernel)
    fs.mkdirSync(path.dirname(shared), { recursive: true })
    fs.renameSync(path.join(dist, 'lib/qvac-grid/sm90/qwen4_exp', kernel), shared)
    write(
      path.join(dist, 'lib/qvac-grid/sm90/qwen4_exp/manifest.json'),
      JSON.stringify({ kernels: [{ ...record, shared: true }] })
    )
    return shared
  }
  const run = () =>
    spawnSync(python, [script, '--source', source, '--dist', dist, '--supplement', supplement], {
      encoding: 'utf8'
    })
  return { dist, bytes, record, run, share }
}

test('a top-level SM90 module identical to a reviewed package kernel is inventoried', (t) => {
  const f = fixture(t)
  write(path.join(f.dist, 'lib/qvac-grid/sm90', kernel), f.bytes)
  const result = f.run()
  assert.equal(result.status, 0, result.stderr)
  const inventory = JSON.parse(
    fs.readFileSync(path.join(f.dist, 'share/qvac-grid/redistribution.json'), 'utf8')
  )
  const entry = inventory.files[`lib/qvac-grid/sm90/${kernel}`]
  assert.deepEqual(entry.licenses, ['Apache-2.0'])
  assert.equal(entry.duplicateOf, 'reviewed package kernel')
})

test('a top-level SM90 module that differs from the reviewed package kernel is rejected', (t) => {
  const f = fixture(t)
  write(path.join(f.dist, 'lib/qvac-grid/sm90', kernel), 'changed kernel\n')
  const result = f.run()
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /Unreviewed npm payload/)
})

test('a top-level module the spec declares for a target without a package copy is inventoried', (t) => {
  const f = fixture(t)
  const module = 'libqvac_grid_qsa_indexer_bf16_h128_neox_sm121a.so'
  write(path.join(f.dist, 'lib/qvac-grid/sm121', module), 'module\n')
  const result = f.run()
  assert.equal(result.status, 0, result.stderr)
  const inventory = JSON.parse(
    fs.readFileSync(path.join(f.dist, 'share/qvac-grid/redistribution.json'), 'utf8')
  )
  const entry = inventory.files[`lib/qvac-grid/sm121/${module}`]
  assert.deepEqual(entry.licenses, ['Apache-2.0'])
  assert.equal(entry.module, 'kernels/specs/tvm_ffi_modules.json')
})

test('a top-level module the spec does not declare for its target is rejected', (t) => {
  const f = fixture(t)
  write(path.join(f.dist, 'lib/qvac-grid/sm121', 'libqvac_grid_unlisted_sm121a.so'), 'module\n')
  const result = f.run()
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /Unreviewed npm payload/)
})

test('a shared kernel record is checked and inventoried at its copy in the target store', (t) => {
  const f = fixture(t)
  f.share()
  const result = f.run()
  assert.equal(result.status, 0, result.stderr)
  const inventory = JSON.parse(
    fs.readFileSync(path.join(f.dist, 'share/qvac-grid/redistribution.json'), 'utf8')
  )
  const entry = inventory.files[`lib/qvac-grid/sm90/_shared/${f.record.sha256}/${kernel}`]
  assert.deepEqual(entry.licenses, ['Apache-2.0'])
})

test('a shared kernel copy that differs from its record is rejected', (t) => {
  const f = fixture(t)
  write(f.share(), 'changed kernel\n')
  const result = f.run()
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /Kernel integrity mismatch/)
})

test('a top-level SM90 module identical to a shared package kernel is inventoried', (t) => {
  const f = fixture(t)
  f.share()
  write(path.join(f.dist, 'lib/qvac-grid/sm90', kernel), f.bytes)
  const result = f.run()
  assert.equal(result.status, 0, result.stderr)
  const inventory = JSON.parse(
    fs.readFileSync(path.join(f.dist, 'share/qvac-grid/redistribution.json'), 'utf8')
  )
  assert.equal(inventory.files[`lib/qvac-grid/sm90/${kernel}`].duplicateOf, 'reviewed package kernel')
})
