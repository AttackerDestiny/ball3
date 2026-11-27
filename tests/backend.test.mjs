import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { PGlite } from '@electric-sql/pglite';

const migration = await readFile(new URL('../supabase/migrations/202611270001_vichop.sql', import.meta.url), 'utf8');
const durableMigration = await readFile(new URL('../supabase/migrations/202611270002_durable_outcome_receipts.sql', import.meta.url), 'utf8');
const secrets = { s1: 'searcher-one-private-token-'.repeat(3), s2: 'searcher-two-private-token-'.repeat(3), k1: 'killer-one-private-token-'.repeat(3), k2: 'killer-two-private-token-'.repeat(3) };
const stableResult = ({ now, activeSearchers, ...result }) => result;

async function fixture() {
  const db = new PGlite();
  await db.exec('CREATE ROLE anon; CREATE ROLE authenticated;');
  await db.exec(migration);
  for (const [label, secret] of Object.entries(secrets)) {
    await db.query('SELECT vichop.provision_device($1,$2,$3)', [label, label.startsWith('s') ? 'searcher' : 'killer', secret]);
  }
  const rpc = async (who, op, args = {}) => (await db.query('SELECT public.vichop_rpc($1,$2,$3::jsonb) AS result', [secrets[who] ?? who, op, JSON.stringify(args)])).rows[0].result;
  const allocate = (who, jobId, more = {}) => rpc(who, 'allocate', { requestId: randomUUID(), jobId, ...more });
  const candidate = async (jobId = randomUUID(), playing = 1) => {
    await db.query("INSERT INTO vichop.candidates VALUES($1,$2,6,clock_timestamp())", [jobId, playing]);
    return jobId;
  };
  const target = async () => {
    const jobId = randomUUID();
    const allocation = await allocate('s1', jobId);
    const publication = await rpc('s1', 'publish', { requestId: randomUUID(), jobId, reservationToken: allocation.reservationToken, level: 12 });
    assert.equal(publication.ok, true);
    await rpc('s1', 'depart', { jobId, eventId: publication.eventId, reservationToken: allocation.reservationToken });
    await db.query("UPDATE vichop.jobs SET slot_ready_at=clock_timestamp()-interval '1 second' WHERE event_id=$1", [publication.eventId]);
    return { jobId, allocation, publication };
  };
  return { db, rpc, allocate, candidate, target };
}

test('device tokens and SQL privilege boundary', async () => {
  const { db, rpc } = await fixture();
  try {
    assert.equal((await rpc('bad-token', 'hello')).error, 'unauthorized');
    assert.equal((await rpc('s1', 'claim', { requestId: randomUUID() })).error, 'forbidden');
    assert.equal((await rpc('k1', 'allocate', { requestId: randomUUID(), jobId: randomUUID() })).error, 'forbidden');
    await db.exec('SET ROLE anon');
    assert.equal((await rpc('s1', 'hello')).role, 'searcher');
    await assert.rejects(db.query('SELECT * FROM vichop.devices'), /permission denied/);
    await assert.rejects(db.query("SELECT vichop.provision_device('x','killer','some-long-enough-secret-for-a-device-123')"), /permission denied/);
    await db.exec('RESET ROLE');
    await db.query("UPDATE vichop.devices SET enabled=false WHERE label='s1'");
    assert.equal((await rpc('s1', 'hello')).error, 'unauthorized');
  } finally { await db.close(); }
});

test('simultaneous callers get exclusive destinations and exact allocation retries', async () => {
  const { db, rpc, allocate, candidate } = await fixture();
  try {
    const c1 = await candidate(), c2 = await candidate();
    const args = { requestId: randomUUID(), jobId: randomUUID() };
    const [a, b] = await Promise.all([rpc('s1', 'allocate', args), allocate('s2', randomUUID())]);
    assert.equal(a.ok, true); assert.equal(b.ok, true);
    assert.notEqual(a.jobId, b.jobId);
    assert.deepEqual(new Set([a.jobId, b.jobId]), new Set([c1, c2]));
    assert.deepEqual(stableResult(await rpc('s1', 'allocate', args)), stableResult(a));
    assert.equal((await rpc('s1', 'allocate', { ...args, previousJobId: randomUUID() })).error, 'idempotency_conflict');
    assert.equal((await allocate('s1', args.jobId, { reservationToken: a.reservationToken })).jobId, a.jobId);
    const arrived = await allocate('s1', a.jobId, { reservationToken: a.token, previousJobId: args.jobId });
    assert.equal(arrived.ok, true);
    assert.equal(arrived.reservationToken, a.token);
    assert.equal((await db.query('SELECT count(*)::integer n FROM vichop.reservations WHERE job_id=$1', [args.jobId])).rows[0].n, 0);
  } finally { await db.close(); }
});

test('expiry fences old tokens and visit history prevents immediate reallocation', async () => {
  const { db, rpc, allocate, candidate } = await fixture();
  try {
    const current = randomUUID(), next = await candidate();
    const a = await allocate('s1', current);
    await db.query("UPDATE vichop.reservations SET expires_at=clock_timestamp()-interval '1 second' WHERE job_id=$1", [next]);
    assert.equal((await rpc('s1', 'renew', { jobId: next, token: a.token })).error, 'reservation_lost');
    assert.equal((await allocate('s1', next, { reservationToken: a.token })).error, 'reservation_expired');
    const b = await allocate('s2', next);
    assert.equal(b.ok, true);
    assert.notEqual(b.reservationToken, a.token);
    assert.equal((await rpc('s1', 'renew', { jobId: next, token: a.token })).error, 'reservation_lost');
    await db.query('DELETE FROM vichop.reservations WHERE job_id=$1', [current]);
    assert.equal((await allocate('s2', current)).error, 'current_server_ineligible');
  } finally { await db.close(); }
});

test('rejected arrivals can escape and failed prepared destinations can be replaced', async () => {
  const { db, rpc, allocate, candidate } = await fixture();
  try {
    const occupied = randomUUID();
    const owner = await allocate('s1', occupied);
    assert.equal(owner.ok, true);
    const first = await candidate(), second = await candidate();
    assert.equal((await allocate('s2', occupied)).error, 'reservation_lost');
    const escape = await allocate('s2', occupied, { skipCurrent: true });
    assert.equal(escape.currentAccepted, false);
    assert.equal(escape.reservationToken, null);
    assert.ok([first, second].includes(escape.jobId));
    const replacement = await allocate('s2', occupied, { skipCurrent: true, failedJobId: escape.jobId });
    assert.notEqual(replacement.jobId, escape.jobId);
    assert.ok([first, second].includes(replacement.jobId));
    await candidate(escape.jobId);
    const stillReplacement = await allocate('s2', occupied, { skipCurrent: true });
    assert.equal(stillReplacement.jobId, replacement.jobId);
    assert.equal((await rpc('s2', 'publish', { requestId: randomUUID(), jobId: occupied, reservationToken: null })).error, 'reservation_lost');
    assert.equal((await db.query('SELECT device_id FROM vichop.reservations WHERE job_id=$1', [occupied])).rows[0].device_id,
      (await db.query("SELECT id FROM vichop.devices WHERE label='s1'")).rows[0].id);
  } finally { await db.close(); }
});

test('discovery election, input rollback, batch cap and shared cooldown', async () => {
  const { db, rpc, allocate } = await fixture();
  try {
    const a = await allocate('s1', randomUUID());
    assert.ok(a.refill?.token);
    const b = await allocate('s2', randomUUID());
    assert.equal(b.refill, null);
    const good = { jobId: randomUUID(), playing: 1, maxPlayers: 6 };
    assert.equal((await rpc('s1', 'discovery', { token: a.refill.token, candidates: [good, { ...good, jobId: 'invalid' }] })).error, 'invalid_arguments');
    assert.equal((await db.query('SELECT count(*)::integer n FROM vichop.candidates')).rows[0].n, 0);
    assert.equal((await rpc('s1', 'discovery', { token: a.refill.token, candidates: Array(201).fill(good) })).error, 'invalid_discovery');
    assert.equal((await rpc('s2', 'discovery', { token: a.refill.token, candidates: [good] })).error, 'discovery_lease_lost');
    assert.equal((await rpc('s1', 'discovery', { token: a.refill.token, candidates: [good], cursor: 'next-page', cooldownSeconds: 90 })).accepted, 1);
    assert.equal((await rpc('s1', 'discovery', { token: a.refill.token, candidates: [good] })).error, 'discovery_lease_lost');
    assert.equal((await allocate('s2', b.reservationToken ? (await db.query("SELECT job_id FROM vichop.reservations r JOIN vichop.devices d ON d.id=r.device_id WHERE d.label='s2' AND is_current")).rows[0].job_id : randomUUID(), { reservationToken: b.reservationToken })).refill, null);
    assert.equal((await rpc('s1', 'hello', { oversized: 'x'.repeat(65536) })).error, 'invalid_request');
  } finally { await db.close(); }
});

test('jobs require acknowledged departure; claims and completion are exclusive and idempotent', async () => {
  const { db, rpc, allocate } = await fixture();
  try {
    const jobId = randomUUID(), a = await allocate('s1', jobId);
    const publicationArgs = { requestId: randomUUID(), jobId, reservationToken: a.reservationToken, level: 12 };
    const p = await rpc('s1', 'publish', publicationArgs);
    assert.deepEqual(stableResult(await rpc('s1', 'publish', publicationArgs)), stableResult(p));
    assert.equal((await rpc('k1', 'claim', { requestId: randomUUID() })).jobId, null);
    const departure = await rpc('s1', 'depart', { jobId, eventId: p.eventId, reservationToken: a.reservationToken });
    assert.ok(departure.slotReadyAt > departure.now);
    assert.equal((await rpc('k1', 'claim', { requestId: randomUUID() })).jobId, null);
    await db.query("UPDATE vichop.jobs SET slot_ready_at=clock_timestamp()-interval '1 second' WHERE event_id=$1", [p.eventId]);
    const claimArgs = { requestId: randomUUID() };
    const [one, two] = await Promise.all([rpc('k1', 'claim', claimArgs), rpc('k2', 'claim', { requestId: randomUUID() })]);
    assert.equal(one.jobId, jobId); assert.equal(two.jobId, null);
    assert.deepEqual(stableResult(await rpc('k1', 'claim', claimArgs)), stableResult(one));
    assert.equal((await rpc('s1', 'cancel_depart', { jobId, eventId: p.eventId })).error, 'target_already_claimed');
    assert.equal((await rpc('k2', 'renew', { jobId, eventId: one.eventId, token: one.token })).error, 'claim_lost');
    assert.equal((await rpc('k1', 'renew', { jobId, eventId: one.eventId, token: one.token })).ok, true);
    const outcomeArgs = { requestId: randomUUID(), eventId: one.eventId, token: one.token, status: 'killed', stingers: 8 };
    const completion = await rpc('k1', 'outcome', outcomeArgs);
    assert.equal(completion.status, 'killed');
    assert.deepEqual(stableResult(await rpc('k1', 'outcome', outcomeArgs)), stableResult(completion));
    assert.equal((await rpc('k1', 'outcome', { ...outcomeArgs, requestId: randomUUID(), stingers: 9 })).error, 'outcome_conflict');
    assert.equal((await db.query("SELECT count(*)::integer n FROM vichop.jobs WHERE status='killed'")).rows[0].n, 1);
  } finally { await db.close(); }
});

test('incremental migration preserves accepted outcome replay after jobs and transient receipts expire', async () => {
  const { db, rpc, target } = await fixture();
  try {
    // Simulate upgrading an existing gateway rather than relying only on a
    // fresh installation of migration 001. Index creation is repeat-safe.
    await db.exec("CREATE OR REPLACE FUNCTION public.vichop_rpc(p_token text,p_op text,p_args jsonb DEFAULT '{}'::jsonb) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$ SELECT jsonb_build_object('ok',false,'error','old_gateway') $$;");
    await db.exec(durableMigration);
    await db.exec(durableMigration);
    assert.equal((await rpc('k1', 'hello')).ok, true);
    await target();
    const claim = await rpc('k1', 'claim', { requestId: randomUUID() });
    const args = { requestId: randomUUID(), eventId: claim.eventId, token: claim.token, status: 'killed', stingers: 8, rewardKnown: true };
    const accepted = await rpc('k1', 'outcome', args);
    assert.equal(accepted.ok, true);
    // Put an accepted receipt beyond the old one-hour retention, then fill the
    // same device's transient cache to its cap and prune the completed job.
    await db.query("UPDATE vichop.jobs SET completed_at=clock_timestamp()-interval '2 days' WHERE event_id=$1", [claim.eventId]);
    await db.query("UPDATE vichop.requests SET created_at=clock_timestamp()-interval '2 days',result=jsonb_set(result,'{now}',to_jsonb(1::bigint)) WHERE operation='outcome'");
    await db.exec("INSERT INTO vichop.requests SELECT d.id,'claim','seed-'||g,'seed','{}'::jsonb,clock_timestamp()-interval '30 minutes' FROM vichop.devices d CROSS JOIN generate_series(1,512) g WHERE d.label='k1'; UPDATE vichop.control SET cleanup_at='-infinity';");
    await rpc('k1', 'hello');
    assert.equal((await db.query('SELECT count(*)::integer n FROM vichop.jobs WHERE event_id=$1', [claim.eventId])).rows[0].n, 0);
    // Claim a second target to exercise eviction with the old outcome receipt
    // still present. Its retention must be independent of the transient cap.
    await target();
    await rpc('k1', 'claim', { requestId: randomUUID() });
    assert.equal((await db.query("SELECT count(*)::integer n FROM vichop.requests r JOIN vichop.devices d ON d.id=r.device_id WHERE d.label='k1' AND operation<>'outcome'")).rows[0].n, 512);
    const replay = await rpc('k1', 'outcome', args);
    assert.deepEqual(stableResult(replay), stableResult(accepted));
    assert.ok(replay.now > 1700000000, 'cached transport clock must be fresh');
    await db.exec("UPDATE vichop.devices SET enabled=false WHERE label='k1'");
    assert.equal((await rpc('k1', 'outcome', args)).error, 'unauthorized');
    await db.exec("UPDATE vichop.devices SET enabled=true WHERE label='k1'; UPDATE vichop.requests SET created_at=clock_timestamp()-interval '31 days' WHERE operation='outcome'; UPDATE vichop.control SET cleanup_at='-infinity';");
    await rpc('s2', 'hello');
    assert.equal((await db.query("SELECT count(*)::integer n FROM vichop.requests WHERE operation='outcome'")).rows[0].n, 0);
  } finally { await db.close(); }
});

test('expired claims cannot complete; stale candidate and active target servers are excluded', async () => {
  const { db, rpc, allocate, candidate, target } = await fixture();
  try {
    const { jobId } = await target();
    await candidate(jobId);
    const stale = await candidate();
    await db.query("UPDATE vichop.candidates SET discovered_at=clock_timestamp()-interval '181 seconds' WHERE job_id=$1", [stale]);
    assert.equal((await allocate('s2', randomUUID())).jobId, null);
    const claim = await rpc('k1', 'claim', { requestId: randomUUID() });
    await db.query("UPDATE vichop.jobs SET claim_expires_at=clock_timestamp()-interval '1 second' WHERE event_id=$1", [claim.eventId]);
    assert.equal((await rpc('k1', 'renew', { jobId, eventId: claim.eventId, token: claim.token })).error, 'claim_lost');
    assert.equal((await rpc('k1', 'outcome', { requestId: randomUUID(), eventId: claim.eventId, token: claim.token, status: 'killed' })).error, 'claim_lost');
  } finally { await db.close(); }
});
