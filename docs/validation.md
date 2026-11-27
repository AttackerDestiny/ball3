# Rewrite validation

Validated November 27, 2026, using Roblox MCP, hosted Supabase, deterministic Lua tests and PostgreSQL tests.

## Deployed setup

- Free Supabase project: `amussoxvzzcefefcddwg`, region `us-west-1`.
- All three schema migrations applied, including automatic device enrollment. Devices have separate revocable tokens; public support bundles contain no credentials. Private owner loaders include only their role enrollment key and public project settings.
- `BssAltVer8` / user ID `8168935192`: killer.
- `Noober76823` / user ID `10877659532`: searcher.
- Two hosted owner `loadstring` loaders published and fetched successfully by the connected clients. Each automatically created its account/role identity, enrolled a private token, wrote configuration and cached its role bundle. No manual file copying or configuration was required. Teleport continuation loads the cached local script.

## Live observations

The initial readiness-gated pilot completed 56 measured searcher cycles averaging 8.47 seconds, with a 6.77–10.47 second range. An earlier aggressive variant removed game-loaded, character and UI gates, starting its one-second scan when monster data appeared and skipping the departure RPC on empty servers. Its first 13 measured cycles averaged 4.60 seconds, with a 2.87–16.36 second range. That variant was superseded after repeated native hangs; these timings do not describe the current stability mitigation.

These intervals come from backend arrival records at different exact JobIds. They include the transition to a new executable client context; they do not imply that every character, asset or loading overlay has finished loading. They describe these test clients and network conditions, not a guaranteed fleet-wide duration.

The killer claimed a live job, reached its exact server, claimed a hive, confirmed a kill and recorded a three-stinger increase. Its inventory changed from 2660 to 2663. The hosted job recorded `killed` and `stingers=3`; its local statistics file and runtime agreed. Later zero-reward deaths were stored as zero, and a target disappearance without confirmation was stored as failure.

An overlapping manual hive test exposed a shared-tween/anchor problem during the pilot. Hive claiming now has one owner per runtime, local approach state, bounded attempts and guaranteed physics restoration. Its replacement was exercised live: hive ownership confirmed, root unanchored, hunt continued. Dedicated tests cover overlapping calls, cancellation and remote failure.

Two later searcher runs stalled during native teleport requests. The earlier Roblox log recorded `RBXCRASH-HangDetected`; both stopped after `makePlaceLauncherRequestForTeleport` with no successful transition and later warned that `CorePackages.LuauForgeChunks.bundled` line 40448 had run for roughly 19.5 seconds. Successful aggressive hops occurred only 1.9–4.5 seconds after the preceding transition.

A two-second native sample of the frozen searcher captured a Roblox worker inside `libOpiumwareNative.dylib` waiting for a recursive mutex throughout the sample; numerous executor workers waited on the same lock path. A healthy killer comparison showed executor workers waiting on their work condition instead. Even a trivial Lua probe timed out on the frozen searcher, while the killer remained responsive. This supports a native executor/engine transition lock problem; it does not identify the exact triggering call or establish that every native wait has the same cause. Private diagnostic samples are saved under `.local/diagnostics/`.

The current mitigation retains early allocation and the one-second monster scan but gates searcher teleports on `game:IsLoaded()` and a minimum four seconds since runtime creation. Character and interface readiness are not required. Both roles block new native HTTP requests during teleport preparation and transit, drain already-running requests for up to 12 seconds and defer the hop if callbacks remain. A 45-second progress watchdog handles stalls while Lua remains responsive; it cannot run when the executor itself is locked. Failed queued continuation now prevents teleporting, and cached source can recover from its staged copy.

That mitigation alone did not resolve the native hang: an unprobed run completed nine backend arrivals from 08:39:11 through 08:39:56 UTC, averaging 5.73 seconds (5.19–6.25). Its next teleport at 08:40:00 stalled with the same CorePackages warning. A second native sample reproduced the executor mutex wait. No MCP data probes were sent during that run; the connector's background WebSocket remained active. These observations rule out direct polling as a necessary trigger for that occurrence, while leaving background connector activity as a possible confound.

Opiumware autoexecute was installed locally and queued continuation disabled. Queue-free continuation alone also reproduced the hang. A subsequent run excluded only searcher account `10877659532` from MCP autoexecute while leaving its Vichop dispatcher active; the killer retained MCP. That run continued through repeated hops and target publication. This supports an interaction with the Mac executor/connector transport, without proving the precise native defect. The account-specific exclusion remains installed for this Mac test. `tools/install_opiumware.py --restore-mcp` restores the backed-up connector autoexecute file; `--isolate-mcp-user-id 10877659532` reproduces the isolation. These local Mac diagnostics are not used on Delta Android, which has not been tested live in this session.

The isolated run recorded 105 distinct arrivals from 08:54:51 through 09:04:39 UTC, with arrivals still current at the final observation. This is roughly ten minutes of successful cached continuation and publication, not a long-term stability guarantee.

The killer was observed stuck inside geometry while its AlignPosition target remained roughly 100 studs away and a level-six bee stayed at full health. Both torso parts had `CanCollide=true` despite the initial noclip pass; the root was unanchored and the movement constraint correctly configured. Combat now reapplies tracked collision settings on every physics step and disconnects that writer before restoring the original properties. After correction, the live killer total increased from five to nine confirmed kills; hosted outcomes provide the corresponding completion records.

The four new hosted kill outcomes recorded stinger gains of 1, 2, 2 and 1, totaling six. Other jobs safely ended with `hive_unavailable`; the run did not establish successful hive acquisition in every destination.

Searcher controller regressions also fix failed-handoff deadlocks after killer claims, expired destinations and lost publication leases. Killer hive claiming waits for delayed replication; reward tracking preserves inventory gains already seen before death and allows delayed reward chunks. These correctness fixes are independently tested.

Roblox MCP client IDs change during teleports and can temporarily disappear. A connector timeout during an active hop is not by itself evidence that the role script stopped; subsequent clients and backend arrivals were used to verify continuation.

## Subsequent killer hang

At 09:37:00 UTC (01:37 Pacific), the killer completed a native teleport and connected to the destination. Game activity stopped roughly 3.5 seconds after arrival while the HUD showed `CLAIMING_HIVE`. At 09:37:26 it produced the same CorePackages line 40448 warning, reporting 22.646 seconds. A native thread sample captured the repeated `libOpiumwareNative.dylib` recursive-mutex wait, and a trivial Lua probe timed out. This is evidence of another native executor lock; the HUD state does not establish that hive claiming caused it. Its saved configuration already disabled queued continuation. Totals remained saved at 12 kills and 23 stingers.

The user relaunched the killer. The Mac helper now accepts repeated `--isolate-mcp-user-id` options and preserves previously excluded accounts across invocations, including the old single-account guard. Both test accounts are excluded from MCP in Bee Swarm only; their local role dispatcher and backend reporting continue. Other accounts and other games retain the connector, and restoration copies the original backup byte for byte. The refreshed killer completed a further teleport at 09:44:56 with MCP absent from the destination. This is a scoped diagnostic mitigation, not proof that the underlying native defect has been cured.

## Automated checks

`npm test` passes 84 checks, with two optional native PostgreSQL checks skipped in the default command:

- Thirteen SQL checks: coordination, durable outcomes, enrollment authorization, idempotent identity, account/role separation and revocation.
- Twenty-three shared-runtime checks: transport, startup, role switching, cached continuation, failures, watchdog isolation, arrival settling, native HTTP quiescence and secret handling.
- Eighteen installer checks: automatic files/configuration, stable retried identity, account/role separation, duplicate starts, overlapping installation, bounded failures, Opiumware autoexecute, exact host marker verification and recovery.
- Seven searcher checks: early prefetch, empty hops, bounded replication and target handoff recovery.
- Seven hive checks: ownership, physics cleanup, concurrent callers, replication wait and unconfirmed claims.
- Three combat movement checks: torso collision resets, cleanup and respawn ownership.
- Nine reward checks: ordering, unrelated changes, consumption, unknown inventory, retained gains and delayed chunks.
- Four temporary-file helper checks: multiple MCP exclusions, accumulated selections, migration of the earlier single-account guard, exact restoration and account/place scoping.

The optional native PostgreSQL coordination test previously passed with 24 simultaneous connections, 60 simulated searchers and 60 simulated killers. The new enrollment test passed with 24 simultaneous connections for both identical retries and competing-token races, preserving one device and its winning token. These are local transaction checks, not hosted latency or game performance.

```sh
npm test
npm run check
VICHOP_POSTGRES_MODULE_ROOT=/tmp/vichop-sql-tests node --test tests/backend.postgres.test.mjs
VICHOP_POSTGRES_MODULE_ROOT=/tmp/vichop-sql-tests node --test tests/enrollment.postgres.test.mjs
```

Optional native tests require the external dependencies documented in their source. `npm run check` verifies deterministic bundles and compiles all ten source/bundle files without executing them. Both generated private installers were also compiled before their first publication; upload verification compares the fetched bytes with the local installer.

Supabase Free retains finite bandwidth, storage and shared compute. The backend's correctness tests simulate many clients; this session did not run a large real cloudphone fleet or establish a long-term free-tier usage measurement. Monitor hosted usage before continuous large-fleet operation.

## Asia backend cutover

The application backend was migrated to project `wzmtrhfcogpxiekknvjk` in Singapore. Original loader URLs and API compatibility forwarding were verified, with existing device authorization preserved. See [migration notes](asia-migration.md) for snapshot counts, cutover behavior and cloudphone update instructions. Historical observations above refer to the backend active at their recorded time.

## Nectar, walking and AFK preset update

The updated suite passes 104 checks. Twenty new checks cover planter selections/ownership/timing, combat token priority and flame lifecycle, hazard filtering, settings activation/persistence and visual restoration. The role bundles compile. Both Mac clients loaded the preset while stationary with hopping paused; the killer showed the new settings controls and a 30 FPS cap. An eight-second walking pilot moved around Dandelion Field on the ground, and live planter reads left immature planters unharvested. No live Vicious Bee or Dark Scythe was available for the new combat verification. A full two-hour planter lifecycle and Delta Android execution remain unobserved. See [features](features.md) for behavior and validation limits.
