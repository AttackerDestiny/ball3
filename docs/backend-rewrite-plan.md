# Firebase replacement and rewrite proposal

Research date: November 26, 2026 (America/Los_Angeles).

Historical proposal, superseded by the implemented v2 rewrite. The free Supabase project and transactional gateway are now deployed; current installation details are in [setup.md](setup.md). References to the old Lua line numbers and Firebase workload below describe the pre-rewrite code, not the generated v2 scripts. Live validation results are recorded separately.

## Recommended method

Use **Supabase Free, with PostgreSQL functions exposed through its HTTPS REST API**. Put allocation, history checks, reservations and killer claims in database transactions. Keep the Luau clients small and give them operation endpoints instead of direct access to coordination records.

The accounts run on separate cloudphones, so the shared backend must be reachable over the internet. This approach does not require an extra computer to stay online, a new VPS, or WebSocket support in every executor. Supabase supports a direct REST interface and callable database functions: [Data API](https://supabase.com/docs/guides/api), [database functions](https://supabase.com/docs/guides/database/functions).

This is a realistic free-tier design, not a guarantee of unlimited free hosting. Current fleet size, actual hop times and executor compatibility still need measurement. The repository documents a ten-searcher workload; that is the sizing example below, not a newly confirmed account count.

## Why the existing project spends bandwidth and time

This is a transient coordination workload, rather than a large permanent database:

- `searcher_support.lua:883` selects a destination by reading personal history, reading fleet history, reserving with an ETag GET/PUT, and deleting the candidate. That is at least five requests for a successful candidate, before cache refreshes or retries.
- `searcher_support.lua:512` and `killer_support.lua:596` implement atomic changes through a read followed by a conditional write. Server-side transactions can perform these checks in one round trip.
- `killer_support.lua:17` sets two-second queue polling. A continuously idle killer could make approximately 43,200 queue requests per day, excluding request latency and other work.
- `killer_support.lua:2565` polls the job during slot handoff. The backend can return the release deadline with the claim instead of repeatedly returning the whole record.
- Clients also coordinate candidate refills, cleanup, heartbeats and active-searcher counts. Compact operation responses can carry several of these updates together.

The current queries already have limits and indexes. The recommendation is based on request count and client-side orchestration, not a claim that this version repeatedly downloads the whole database.

The README reports a previous 17.6 GB/month workload and estimates 1.5–3 GB/month after earlier changes. These are historical documentation, not measurements from this session. Its response-body counter excludes protocol and encryption overhead; Firebase explicitly includes those in downloaded traffic. The Firebase console is needed to identify which quota is actually being exhausted. See [Firebase billing](https://firebase.google.com/docs/database/usage/billing).

## Alternatives checked

| Method | Relevant current limits or requirement | Fit for this project |
| --- | --- | --- |
| **Supabase Free + PostgreSQL RPC** | Unlimited API requests; 500 MB database; 5 GB monthly egress; 2 million Realtime messages/month; 200 peak Realtime connections; inactive free projects pause after one week | Recommended hosted option. Keep records short-lived and responses small. Use database RPC directly. |
| **Cloudflare Workers + SQLite Durable Objects** | 100,000 Worker requests/day; 100,000 Durable Object request units/day; 100,000 SQLite rows written/day, including deletes; other compute/read limits also apply | Good coordination primitives, but daily request/write ceilings are a poor default for a fast continuously hopping fleet. |
| **Coordinator + SQLite on existing hardware** | A reachable computer must remain online; no vendor database request quota | Best way to remove database-service quotas. Cloudphones would need a reliable authenticated internet endpoint to that machine. |
| **Upstash Redis Free** | 500,000 commands/month; 250 MB storage; 10 GB monthly bandwidth | Command allowance is small for continuous fleet coordination. |

Sources: [Supabase pricing](https://supabase.com/pricing), [Workers limits](https://developers.cloudflare.com/workers/platform/limits/), [Durable Objects pricing](https://developers.cloudflare.com/durable-objects/platform/pricing/), [Upstash pricing](https://upstash.com/pricing/redis), [SQLite transactions](https://sqlite.org/transactional.html).

Cloudflare WebSocket hibernation and reduced message request accounting help, but connections still require upgrade requests and SQL writes remain separately metered. Teleports also destroy connections. It should not be presented as an unlimited free solution.

## Proposed coordination flow

```mermaid
flowchart LR
    S[Searcher cloudphones] -->|Small authenticated HTTPS operations| R[Supabase REST RPC]
    K[Killer cloudphone] -->|Atomic claim, renew, complete| R
    R --> P[(PostgreSQL transactions)]
    S -->|One elected discovery worker| B[Roblox public server list]
    B -->|Candidate batches| S
    P -. Optional job notification .-> K
```

Suggested operations, with names illustrative until implementation:

| Operation | Work performed together |
| --- | --- |
| `allocate_next` | Validate current/previous servers and visit history, choose a fresh eligible candidate, reserve it, return one destination and lease token. |
| `ack_arrival` | Verify actual destination and lease token, record the visit, update presence, reconcile previous transit state. |
| `publish_target` | Idempotently publish a live-target event and return its ID. A separate departure acknowledgement records the slot-release deadline. |
| `claim_next` | Select and atomically claim one fresh target after departure is acknowledged and its release grace deadline has elapsed; return the destination, event ID and claim token. Return an empty result when no job is eligible. |
| `renew` | Validate ownership and renew the relevant current/prepared reservations or killer claim; include active-searcher count when needed. |
| `complete` | Validate event and claim token, commit one terminal outcome, return the recorded result for an identical retry, and reject conflicting or stale attempts. |
| `discovery_acquire` / `discovery_commit` | Elect one searcher to fetch Roblox pages; accept bounded candidate batches and share the cursor and rate-limit cooldown. |

Use a stable fleet identifier and version the RPC contract. PostgreSQL owns the clock, lease expiry and transaction decisions. Row locking and uniqueness constraints must prevent two phones from reserving the same destination or claiming the same event. Every lease has a generation/token, and every retriable allocation/publication/completion has an idempotency key.

Keep server-list discovery on one elected searcher initially. Database functions do not replace arbitrary outbound HTTP workers; this preserves the known client-side Roblox API path and avoids requiring Supabase Edge Functions. The free Edge Functions allowance is 500,000 invocations/month, so proxying every operation through one would introduce an unnecessary limit.

Start with compact HTTPS polling for the killer. The same call should check and claim work atomically. Add targeted Realtime notifications only after checking the actual cloudphone executor: generic HTTP is present in the scripts, but WebSockets are not established as available. Notifications only prompt a claim attempt; ownership still comes from the transaction. Subscribe only to actionable queue events, not all reservation/heartbeat changes. Realtime message usage grows with subscriber deliveries: [message accounting](https://supabase.com/docs/guides/platform/manage-your-usage/realtime-messages).

## Making the free plan viable

Bound candidate/visit/job retention with expiry filters and batched cleanup. Store current coordination state and short-lived outcomes, rather than unbounded logs. Keep lifetime statistics local as today unless a later requirement explicitly moves them.

An illustrative 30-day budget for ten continuously running searchers, assuming two small RPC responses per full hop cycle plus one continuously idle killer polling every two seconds:

| Full hop cycle, including teleport/loading | Searcher requests/day | Killer polls/day | Response bodies/month at an average 256 bytes across all responses |
| --- | ---: | ---: | ---: |
| 5 seconds | 345,600 | 43,200 | 2.99 GB |
| 10 seconds | 172,800 | 43,200 | 1.66 GB |
| 20 seconds | 86,400 | 43,200 | 1.00 GB |
| 30 seconds | 57,600 | 43,200 | 0.77 GB |

These are calculations, not a benchmark or an upper bound. The five-second row is an aggressive theoretical example; the current five-second scan is not the full hop duration. Authentication, candidate batches, publication, renewal, cleanup, retries, larger responses and Realtime are additional traffic. At a 20-second cycle, doubling the assumed average response size to 512 bytes doubles body traffic to approximately 1.99 GB/month. Actual Supabase dashboard egress and database size determine fit; [egress accounting](https://supabase.com/docs/guides/platform/manage-your-usage/egress) covers multiple services.

Do not broadcast every heartbeat or download database branches. Return one destination or one job, and use empty/minimal acknowledgements. Monitor actual egress and retention growth during a representative run before migrating the full fleet. Supabase is the best hosted candidate here because it does not impose the 100,000 daily API request ceiling, but shared compute and egress remain finite.

## Requirements to preserve in a full rewrite

1. Provision a persistent Supabase Auth identity for each client and explicit fleet/role membership. Persist/refresh its session across teleports rather than signing up each hop. The project publishable key identifies the application; the client's Auth JWT supplies identity. Never embed a service-role/admin key in public scripts. Configure RLS and restrict function execution grants. A privileged `SECURITY DEFINER` function must explicitly validate identity/role, set an empty search path and qualify table names; table RLS alone does not constrain it. See [API keys](https://supabase.com/docs/guides/api/api-keys) and the database-functions guide above.
2. Persist session, expected destination, event ID and lease tokens across teleport. Use a bounded transit phase and arrival acknowledgement: a claim must not expire merely because loading takes longer than a normal heartbeat interval.
3. Exclude servers with active targets or killer claims from normal search allocations so a new searcher cannot take the vacated killer slot. Preserve the release grace deadline and exact-JobId destination checks.
4. Keep HTTP retries bounded and idempotent, respect upstream `Retry-After`, and maintain leases independently of waiting for work. Use short database RPCs; do not hold database connections open for long polling. A later separate long-poll service would also need to respect executor timeouts (the current configured HTTP timeout is 15 seconds).
5. Preserve real kill/reward confirmation, local lifetime/session statistics, resume-file recovery and duplicate-runtime cleanup. Backend completion can be idempotent; external webhook delivery must not be advertised as exactly once.
6. Separate coordination, teleport, detection, combat, UI and persistence into source modules, with generated standalone role scripts for the existing loader/autoexecute workflow.

## Rewrite order and checks

First implement the schema, transactional RPC operations and a simulated fleet. Verify exclusive allocations/claims under concurrency, token fencing after expiry, retry idempotency, transit recovery and bounded retention. Then rewrite the shared Luau transport/resume layer and each role controller, preserving the loader contract and local stats.

Validate with one searcher and one killer on the real cloudphone executor before expanding. Record destination-allocation latency, request count, actual hop duration, duplicate assignments, recovery behavior and provider usage. Push can reduce the current two-second job-discovery wait; fewer round trips should reduce destination preparation. Roblox teleport/loading time and server-list rate limits remain outside this backend's control. No numeric speedup has been measured yet.

Provisioning/deployment and the full rewrite are subsequent work. This proposal intentionally leaves the current Firebase scripts runnable while the replacement method is reviewed.
