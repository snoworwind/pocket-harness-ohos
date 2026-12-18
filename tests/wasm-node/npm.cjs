'use strict';
// No package downloads in the test. Resolve fixtures via NODE_PATH or the cwd.
const assert = require('node:assert/strict');
const { createRequire } = require('node:module');
const fromCwd = createRequire(`${process.cwd()}/wasm-fixtures.cjs`);
assert.equal(WebAssembly.wamrVersion, '2.4.6');
async function main() {
  const xxhash = await fromCwd('xxhash-wasm')();
  assert.equal(xxhash.h64ToString('hello'), '26c7827d889f6da3');
  const { sha256 } = fromCwd('hash-wasm');
  assert.equal(await sha256('hello'), '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824');
  const SQL = await fromCwd('sql.js')();
  const db = new SQL.Database();
  db.run('CREATE TABLE test(v); INSERT INTO test VALUES (20), (22)');
  const saved = db.export();
  db.close();
  const reopened = new SQL.Database(saved);
  assert.deepEqual(reopened.exec('SELECT sum(v) FROM test')[0].values, [[42]]);
  reopened.close();
  console.log('WAMR addon: xxhash-wasm + hash-wasm + sql.js passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
