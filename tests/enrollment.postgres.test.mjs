// Optional genuine multi-session enrollment check; shares the external runtime
// used by backend.postgres.test.mjs, without adding repository dependencies.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { readFile, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { randomBytes, randomUUID, createHash } from 'node:crypto';
import { createServer } from 'node:net';

test('PostgreSQL: enrollment races preserve one device and the winning credential',
  { skip: !process.env.VICHOP_POSTGRES_MODULE_ROOT, timeout: 120000 }, async () => {
  const require = createRequire(join(process.env.VICHOP_POSTGRES_MODULE_ROOT, 'package.json'));
  const { default: EmbeddedPostgres } = await import(pathToFileURL(require.resolve('embedded-postgres')));
  const { Pool } = require('pg');
  const server = createServer();
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  const port = server.address().port;
  await new Promise(resolve => server.close(resolve));
  const dir = await mkdtemp(join(tmpdir(), 'vichop-enrollment-'));
  const password = randomBytes(24).toString('hex');
  const cluster = new EmbeddedPostgres({ databaseDir: dir, port, user: 'postgres',
    password, persistent: false, onLog() {}, onError() {} });
  let pool;
  try {
    await cluster.initialise();
    await cluster.start();
    pool = new Pool({ host: '127.0.0.1', port, user: 'postgres', password, database: 'postgres', max: 24 });
    const backgroundErrors = [];
    pool.on('error', error => backgroundErrors.push(error));
    await pool.query('CREATE ROLE anon; CREATE ROLE authenticated;');
    for (const name of ['202611270001_vichop.sql', '202611270003_auto_enrollment.sql']) {
      await pool.query(await readFile(new URL('../supabase/migrations/' + name, import.meta.url), 'utf8'));
    }
    const setupKey = randomBytes(32).toString('hex');
    await pool.query("INSERT INTO vichop.installations(role,key_hash) VALUES('searcher',$1)",
      [createHash('sha256').update(setupKey).digest('hex')]);
    const installation = randomUUID(), token = randomBytes(32).toString('hex');
    const enroll = async (id, credential) => (await pool.query("SELECT public.vichop_enroll($1,'searcher',$2,'1234567890',$3) result",
      [setupKey, id, credential])).rows[0].result;
    const retries = await Promise.all(Array.from({ length: 24 }, () => enroll(installation, token)));
    assert.equal(retries[0].ok, true);
    for (const result of retries) assert.deepEqual(result, retries[0]);
    assert.equal((await pool.query('SELECT count(*)::integer n FROM vichop.devices')).rows[0].n, 1);
    assert.equal((await pool.query('SELECT count(*)::integer n FROM vichop.enrollments')).rows[0].n, 1);

    const contested = randomUUID();
    const credentials = [randomBytes(32).toString('hex'), randomBytes(32).toString('hex')];
    const attempts = await Promise.all(Array.from({ length: 24 }, async (_, i) => ({
      credential: credentials[i % 2], result: await enroll(contested, credentials[i % 2]),
    })));
    const successful = attempts.filter(a => a.result.ok), rejected = attempts.filter(a => !a.result.ok);
    assert.equal(successful.length, 12);
    assert.equal(rejected.length, 12);
    assert.equal(new Set(successful.map(a => a.credential)).size, 1);
    assert.equal(rejected.every(a => a.result.error === 'token_mismatch'), true);
    const stored = (await pool.query('SELECT token_hash FROM vichop.devices WHERE id=$1', [successful[0].result.deviceId])).rows[0].token_hash;
    assert.equal(stored, createHash('sha256').update(successful[0].credential).digest('hex'));
    assert.equal((await pool.query('SELECT count(*)::integer n FROM vichop.devices')).rows[0].n, 2);
    assert.equal((await pool.query('SELECT count(*)::integer n FROM vichop.enrollments')).rows[0].n, 2);
    assert.deepEqual(backgroundErrors, []);
  } finally {
    if (pool) await pool.end();
    await cluster.stop().catch(() => {});
    await rm(dir, { recursive: true, force: true });
  }
});
