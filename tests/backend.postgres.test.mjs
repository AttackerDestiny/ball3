// Optional genuine multi-session test. Dependencies stay outside the project:
// npm install --prefix /tmp/vichop-pg embedded-postgres@17.6.0-beta.15 pg
// VICHOP_POSTGRES_MODULE_ROOT=/tmp/vichop-pg node --test tests/backend.postgres.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { readFile, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { randomBytes, randomUUID } from 'node:crypto';
import { createServer } from 'node:net';
import { performance } from 'node:perf_hooks';

test('PostgreSQL: 24 sessions, 60 searchers, exclusive claims, retry races and bounded receipts',
  { skip: !process.env.VICHOP_POSTGRES_MODULE_ROOT, timeout: 120000 }, async (t) => {
  const require = createRequire(join(process.env.VICHOP_POSTGRES_MODULE_ROOT, 'package.json'));
  const { default: EmbeddedPostgres } = await import(pathToFileURL(require.resolve('embedded-postgres')));
  const { Pool } = require('pg');
  const server = createServer();
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  const port = server.address().port;
  await new Promise(resolve => server.close(resolve));
  const dir = await mkdtemp(join(tmpdir(), 'vichop-postgres-'));
  const password = randomBytes(24).toString('hex');
  const cluster = new EmbeddedPostgres({ databaseDir: dir, port, user: 'postgres', password,
    persistent: false, onLog() {}, onError() {} });
  let pool;
  try {
    await cluster.initialise();
    await cluster.start();
    pool = new Pool({ host: '127.0.0.1', port, user: 'postgres', password, database: 'postgres', max: 24 });
    const backgroundErrors = [];
    pool.on('error', error => backgroundErrors.push(error));
    await pool.query('CREATE ROLE anon; CREATE ROLE authenticated;');
    await pool.query(await readFile(new URL('../supabase/migrations/202611270001_vichop.sql', import.meta.url), 'utf8'));
    const rpc = async (token, op, args = {}) => (await pool.query('SELECT public.vichop_rpc($1,$2,$3::jsonb) AS result', [token, op, JSON.stringify(args)])).rows[0].result;
    const phones = Array.from({ length: 60 }, (_, i) => ({ id: i, current: randomUUID(), secret: randomBytes(32).toString('hex') }));
    const killers = Array.from({ length: 60 }, (_, i) => ({ id: i, secret: randomBytes(32).toString('hex') }));
    await Promise.all([...phones.map(p => pool.query('SELECT vichop.provision_device($1,$2,$3)', [`searcher-${p.id}`, 'searcher', p.secret])),
      ...killers.map(p => pool.query('SELECT vichop.provision_device($1,$2,$3)', [`killer-${p.id}`, 'killer', p.secret]))]);
    await pool.query("INSERT INTO vichop.candidates SELECT gen_random_uuid(),1,6,clock_timestamp() FROM generate_series(1,180)");
    const started = performance.now();
    const allocations = await Promise.all(phones.map(p => rpc(p.secret, 'allocate', { requestId: randomUUID(), jobId: p.current })));
    assert.equal(allocations.every(a => a.ok && a.jobId && a.token && a.reservationToken), true);
    assert.equal(new Set(allocations.map(a => a.jobId)).size, phones.length);
    assert.equal((await pool.query('SELECT count(*)::integer n FROM vichop.reservations')).rows[0].n, 120);
    // Identical requests race through separate database connections. Device row
    // locking must make every response identical, with only one stored receipt.
    const same = { requestId: randomUUID(), jobId: phones[0].current, reservationToken: allocations[0].reservationToken };
    const retries = await Promise.all(Array.from({ length: 24 }, () => rpc(phones[0].secret, 'allocate', same)));
    for (const retry of retries) {
      const { now, activeSearchers, ...stable } = retry;
      const { now: originalNow, activeSearchers: originalCount, ...originalStable } = retries[0];
      assert.deepEqual(stable, originalStable);
    }
    assert.equal((await pool.query('SELECT count(*)::integer n FROM vichop.requests WHERE request_id=$1', [same.requestId])).rows[0].n, 1);
    const publications = await Promise.all(phones.map((p, i) => rpc(p.secret, 'publish', {
      requestId: randomUUID(), jobId: p.current, reservationToken: allocations[i].reservationToken, level: 10 })));
    assert.equal(publications.every(p => p.ok && p.eventId), true);
    await Promise.all(phones.map((p, i) => rpc(p.secret, 'depart', {
      jobId: p.current, eventId: publications[i].eventId, reservationToken: allocations[i].reservationToken })));
    await pool.query("UPDATE vichop.jobs SET slot_ready_at=clock_timestamp()-interval '1 second'");
    // Force a cleanup election to collide with live claims/renewals. It must not
    // deadlock on the singleton control row or invalidate live reservations.
    await pool.query("UPDATE vichop.control SET cleanup_at='-infinity'");
    const claims = await Promise.all(killers.map(k => rpc(k.secret, 'claim', { requestId: randomUUID() })));
    assert.equal(claims.every(c => c.ok && c.jobId && c.token), true);
    assert.equal(new Set(claims.map(c => c.eventId)).size, phones.length);
    const renewals = await Promise.all(killers.map((k, i) => rpc(k.secret, 'renew', {
      jobId: claims[i].jobId, eventId: claims[i].eventId, token: claims[i].token })));
    assert.equal(renewals.every(r => r.ok), true);
    const outcomes = await Promise.all(killers.map((k, i) => rpc(k.secret, 'outcome', {
      requestId: randomUUID(), eventId: claims[i].eventId, token: claims[i].token,
      status: 'killed', stingers: i % 2 ? 0 : 8, rewardKnown: i % 2 === 0 })));
    assert.equal(outcomes.every(o => o.ok), true);
    assert.equal(outcomes.filter(o => o.stingers === null).length, 30);
    assert.equal((await pool.query("SELECT count(*)::integer n FROM vichop.jobs WHERE status='killed'")).rows[0].n, 60);
    t.diagnostic(`60 complete searcher/killer flows over 24 real PostgreSQL sessions: ${Math.round(performance.now() - started)} ms (local machine, not hosted latency)`);
    // Receipt retention stays bounded even when the global time sweep cannot
    // keep up with a fast phone. Empty claim polls must create no receipts.
    const before = Number((await pool.query('SELECT count(*)::integer n FROM vichop.requests')).rows[0].n);
    await Promise.all(Array.from({ length: 100 }, () => rpc(killers[0].secret, 'claim', { requestId: randomUUID() })));
    assert.equal(Number((await pool.query('SELECT count(*)::integer n FROM vichop.requests')).rows[0].n), before);
    t.diagnostic('Empty polls created no receipt rows');
    await pool.query(`INSERT INTO vichop.requests SELECT d.id,'claim','seed-'||g,'seed','{}'::jsonb,clock_timestamp()-interval '30 minutes'
      FROM vichop.devices d CROSS JOIN generate_series(1,510) g WHERE d.label='searcher-0'`);
    // A live allocation after departure is intentionally rejected; use a fresh
    // authorized device and initial allocation to exercise receipt pruning.
    await pool.query("UPDATE vichop.reservations SET departing=false WHERE job_id=$1", [phones[0].current]);
    await rpc(phones[0].secret, 'allocate', { requestId: randomUUID(), jobId: phones[0].current, reservationToken: allocations[0].reservationToken });
    assert.equal(Number((await pool.query("SELECT count(*)::integer n FROM vichop.requests r JOIN vichop.devices d ON d.id=r.device_id WHERE d.label='searcher-0'")).rows[0].n), 512);
    assert.deepEqual(backgroundErrors, []);
  } finally {
    if (pool) await pool.end();
    await cluster.stop().catch(() => {});
    await rm(dir, { recursive: true, force: true });
  }
});
