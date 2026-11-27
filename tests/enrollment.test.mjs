import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { randomUUID, createHash } from 'node:crypto';
import { PGlite } from '@electric-sql/pglite';

const migrations = await Promise.all([
  '202611270001_vichop.sql', '202611270003_auto_enrollment.sql',
].map(name => readFile(new URL('../supabase/migrations/' + name, import.meta.url), 'utf8')));
const setup = { searcher: 'searcher-private-setup-key-'.repeat(3), killer: 'killer-private-setup-key-'.repeat(3) };
const hash = value => createHash('sha256').update(value).digest('hex');
const device = (role = 'searcher', more = {}) => ({ setupKey: setup[role], role,
  installation: randomUUID(), user: '1234567890', token: 'phone-private-token-' + randomUUID(), ...more });

async function fixture() {
  const db = new PGlite();
  await db.exec('CREATE ROLE anon; CREATE ROLE authenticated;');
  for (const migration of migrations) await db.exec(migration);
  for (const [role, key] of Object.entries(setup)) {
    await db.query('INSERT INTO vichop.installations(role,key_hash) VALUES($1,$2)', [role, hash(key)]);
  }
  const enroll = async d => (await db.query('SELECT public.vichop_enroll($1,$2,$3,$4,$5) AS result',
    [d.setupKey, d.role, d.installation, d.user, d.token])).rows[0].result;
  const rpc = async (token, op = 'hello') => (await db.query('SELECT public.vichop_rpc($1,$2) AS result', [token, op])).rows[0].result;
  const count = async table => (await db.query('SELECT count(*)::integer n FROM vichop.' + table)).rows[0].n;
  return { db, enroll, rpc, count };
}

test('automatic enrollment requires a matching role setup key and hides private tables', async () => {
  const { db, enroll, rpc, count } = await fixture();
  try {
    const d = device();
    assert.equal((await enroll({ ...d, setupKey: 'wrong-private-setup-key-'.repeat(3) })).error, 'unauthorized_setup');
    assert.equal((await enroll({ ...d, setupKey: setup.killer })).error, 'unauthorized_setup');
    assert.equal(await count('devices'), 0);
    await db.exec('SET ROLE anon');
    const enrolled = await enroll(d);
    assert.equal(enrolled.ok, true);
    assert.equal(enrolled.role, 'searcher');
    assert.equal((await rpc(d.token)).deviceId, enrolled.deviceId);
    assert.equal((await rpc(d.token, 'claim')).error, 'forbidden');
    await assert.rejects(db.query('SELECT * FROM vichop.installations'), /permission denied/);
    await assert.rejects(db.query('SELECT * FROM vichop.enrollments'), /permission denied/);
    await assert.rejects(db.query('SELECT * FROM vichop.devices'), /permission denied/);
    await db.exec('RESET ROLE');
    const stored = (await db.query('SELECT token_hash FROM vichop.devices')).rows[0];
    assert.deepEqual(stored, { token_hash: hash(d.token) });
    assert.equal(JSON.stringify(enrolled).includes(d.token), false);
    assert.equal(JSON.stringify(enrolled).includes(d.setupKey), false);
  } finally { await db.close(); }
});

test('repeated enrollment keeps exactly one identity and never overwrites its private token', async () => {
  const { db, enroll, rpc, count } = await fixture();
  try {
    const d = device();
    // PGlite queues these calls; the SQL row lock also protects real sessions.
    const results = await Promise.all(Array.from({ length: 20 }, () => enroll(d)));
    for (const result of results) assert.deepEqual(result, results[0]);
    assert.equal(await count('devices'), 1);
    assert.equal(await count('enrollments'), 1);
    assert.equal((await enroll({ ...d, token: 'replacement-private-token-'.repeat(3) })).error, 'token_mismatch');
    assert.equal((await rpc(d.token)).deviceId, results[0].deviceId);
    assert.equal((await rpc('replacement-private-token-'.repeat(3))).error, 'unauthorized');
    assert.equal((await enroll({ ...d, installation: randomUUID() })).error, 'token_mismatch');
    assert.equal(await count('devices'), 1);
    assert.equal(await count('enrollments'), 1);
  } finally { await db.close(); }
});

test('different accounts, installations and roles receive separate credentials', async () => {
  const { db, enroll, rpc, count } = await fixture();
  try {
    const a = device();
    const b = device('searcher', { installation: a.installation, user: '9876543210' });
    const c = device('killer', { installation: a.installation, user: a.user });
    const d = device('searcher', { user: a.user });
    const results = await Promise.all([a, b, c, d].map(enroll));
    assert.equal(results.every(r => r.ok), true);
    assert.equal(new Set(results.map(r => r.deviceId)).size, 4);
    assert.equal((await rpc(c.token)).role, 'killer');
    assert.equal(await count('devices'), 4);
    assert.equal(await count('enrollments'), 4);
  } finally { await db.close(); }
});

test('revoked devices and setup keys stay revoked while existing device tokens keep their scope', async () => {
  const { db, enroll, rpc, count } = await fixture();
  try {
    const a = device();
    const first = await enroll(a);
    await db.query('UPDATE vichop.devices SET enabled=false WHERE id=$1', [first.deviceId]);
    assert.equal((await enroll(a)).error, 'device_disabled');
    assert.equal((await rpc(a.token)).error, 'unauthorized');
    const b = device();
    const second = await enroll(b);
    await db.query("UPDATE vichop.installations SET enabled=false WHERE role='searcher'");
    assert.equal((await enroll(device())).error, 'unauthorized_setup');
    assert.equal((await enroll(b)).error, 'unauthorized_setup');
    assert.equal((await rpc(b.token)).deviceId, second.deviceId);
    assert.equal(await count('devices'), 2);
  } finally { await db.close(); }
});

test('malformed enrollment rolls back and adding the migration preserves existing devices', async () => {
  const { db, enroll, rpc, count } = await fixture();
  try {
    const valid = device();
    for (const change of [{ role: null }, { role: 'admin' }, { installation: 'not-a-uuid' },
      { installation: 'z'.repeat(36) }, { user: '0' }, { user: '-1' }, { user: '12.5' }, { user: null },
      { token: 'short' }, { token: 'x'.repeat(513) }, { setupKey: null }]) {
      const result = await enroll({ ...valid, ...change });
      assert.equal(result.ok, false);
    }
    assert.equal(await count('devices'), 0);
    assert.equal(await count('enrollments'), 0);
    const secret = 'existing-manually-provisioned-token-'.repeat(2);
    const id = (await db.query("SELECT vichop.provision_device('original','killer',$1) AS id", [secret])).rows[0].id;
    await db.exec(migrations[1]);
    assert.equal((await rpc(secret)).deviceId, id);
    assert.equal((await enroll(valid)).ok, true);
    assert.equal(await count('devices'), 2);
  } finally { await db.close(); }
});
