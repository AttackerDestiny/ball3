# Automatic loaders and backend setup

## Run the killer and searcher

The normal setup uses exactly two private owner URLs. Open `.local/loaders/killer_loadstring.lua` for the killer's complete line and `.local/loaders/searcher_loadstring.lua` for the searcher's complete line. The same links are recorded in `.local/loaders/links.json`.

The production target is Delta on Android. Actual Android execution and teleport continuation have not yet been verified live. The connected Mac Opiumware client is used for testing.

Join Bee Swarm Simulator in Delta on each Android phone, then execute the appropriate line:

```lua
-- Killer session: use its private owner URL.
loadstring(game:HttpGet("YOUR_PRIVATE_KILLER_LOADER_URL?v=" .. os.time()))()
```

```lua
-- Searcher sessions: use the private searcher URL.
loadstring(game:HttpGet("YOUR_PRIVATE_SEARCHER_LOADER_URL?v=" .. os.time()))()
```

The private files already contain the real URLs. No configuration editing, source-file copying or manual device provisioning is needed on the phones. Run one role per Roblox session. On Delta, the installer detects HTTPS requests, local file access and a supported queue-on-teleport function, then uses those functions for automatic continuation.

The installer automatically:

1. Saves a random identity and token separately for that account and role before requesting enrollment.
2. Enrolls the identity using the loader's role enrollment key.
3. Writes account configuration and the complete role script into the executor workspace.
4. Starts the role and enables local continuation after teleports.

The searcher line can be reused across phones; each installation gets a different device token. Teleports use the cached script instead of fetching remote source on every hop. Execute the same loader again to install a published update. Healthy duplicate starts are ignored.

Searchers still prefetch destinations and begin their one-second scan early. Teleports wait for `game:IsLoaded()` and a minimum of four seconds since the Lua runtime started, without waiting for character or interface replication. The automatic installer sets `minimumHopSeconds = 4`; manual configurations can increase it up to 30 seconds.

Both roles block new HTTP requests while preparing or executing a teleport. Preparation waits up to 12 seconds for this runtime's outstanding native requests; if any remain, it retries without teleporting. These mitigate overlap during transitions but have not established a fix for the hangs observed in Mac Opiumware testing. A frozen or exited Roblox process still requires reopening Roblox and executing its loader again.

The two owner URLs are private capabilities even though their objects use public Supabase Storage delivery. Keep their random paths and downloaded enrollment keys private. Each installer contains only the project URL, publishable key and a revocable key for its own role; administrator credentials stay on the publishing machine.

## Update the published loaders

After editing source and passing validation, prepare both private loaders:

```sh
npm run build
npm test
npm run check
python3 tools/publish_loaders.py --project-ref wzmtrhfcogpxiekknvjk
```

This writes complete installer/bundles to `.local/loaders/killer.lua` and `.local/loaders/searcher.lua`, plus the paste-ready lines and `links.json`. It reads project keys through the signed-in Supabase CLI and makes no remote changes. Preserve `.local/loaders/installation.json`: it keeps the owner URLs and enrollment keys stable between builds.

Publish with:

```sh
python3 tools/publish_loaders.py --project-ref wzmtrhfcogpxiekknvjk --publish
```

Publishing registers the hashed role keys, uploads both objects to the `vichop-loaders` bucket at their random owner paths, and verifies their contents. The service-role key is used only by the local publishing process and is excluded from both installers. Phones receive the update when their owner executes the loader again; existing teleport continuations use the previously installed version until then.

## Mac Opiumware test setup

The same two owner loaders also serve the Mac test environment. Opiumware blocks the executor's relative access to `../autoexec`, so an operator can install the local test helper once when needed:

```sh
python3 tools/install_opiumware.py
```

The helper writes `~/Opiumware/autoexec/vichop.lua`, reads it back, and then writes the matching `~/Opiumware/workspace/vichop_autoexec_installed.lua` marker. The installer accepts that exact verified marker when it cannot access the autoexecute folder itself. It identifies Opiumware, disables queued continuation, and uses the autoexecute dispatcher with the saved role configuration. No manual source or configuration copying is required.

Queue-free continuation alone reproduced the native hang. The longer searcher run excluded its MCP background transport. The killer later reproduced the same native lock after arrival while still connected to MCP, so the current Mac diagnostic excludes both selected accounts:

```sh
python3 tools/install_opiumware.py --isolate-mcp-user-id 10877659532 --isolate-mcp-user-id 8168935192
# Restore the backed-up connector autoexecute file when needed:
python3 tools/install_opiumware.py --restore-mcp
```

Both exclusions are active in the current Mac test. Repeated isolation commands preserve previously selected accounts. Each role keeps running through the local dispatcher and reports to the backend; it will no longer appear in MCP after joining a new server. Other accounts and other games keep the original connector. The exact native defect remains unproven. The Android Delta path uses its detected queue function and saved local files from a single pasted loader.

## Administrative setup for a separate backend

The existing project is `wzmtrhfcogpxiekknvjk`. Backend administration is separate from running the phone loaders. For a new installation, create a Supabase project, sign in to the CLI, and apply the migrations once to the fresh database:

```sh
npx supabase login --agent no --output-format text
python3 tools/supabase_admin.py deploy --project-ref YOUR_PROJECT_REF
python3 tools/publish_loaders.py --project-ref YOUR_PROJECT_REF --publish
```

The helper applies migrations in order. The initial migration is not repeatable: do not run the complete deployment against an initialized database. Apply only missing incremental migrations on an existing backend:

```sh
python3 tools/supabase_admin.py deploy --project-ref YOUR_PROJECT_REF --migration 202611270002_durable_outcome_receipts.sql
python3 tools/supabase_admin.py deploy --project-ref YOUR_PROJECT_REF --migration 202611270003_auto_enrollment.sql
```

Migration 002 adds durable outcome recovery. Migration 003 adds private role enrollment and preserves manually provisioned devices and live coordination data. The publisher creates the role key hashes; those database columns never store raw enrollment or device tokens.

To revoke one device, use its returned backend device ID in an owner SQL query:

```sql
update vichop.devices set enabled=false where id='DEVICE_UUID';
```

To disable new enrollment for a role:

```sql
update vichop.installations set enabled=false where role='searcher';
```

Disabling enrollment leaves existing device credentials active. Revoking a device prevents the same saved identity from enrolling again. Publishing preserves the enabled/disabled setting.

## Optional manual installation

Manual provisioning remains available for operators managing their own device configurations. It is unnecessary for automatic loaders.

```sh
python3 tools/supabase_admin.py device --project-ref YOUR_PROJECT_REF --label searcher-01 --role searcher --output .local/searcher-01.json
```

Use a unique label and output file for each device, and `--role killer` for a killer. The helper writes private JSON configuration and stores only the token hash in the database. For this manual path, put the configuration in the executor workspace as `vichop_config_<RobloxUserId>.json` and save the generated role bundle as `vichop_searcher_v2.lua` or `vichop_killer_v2.lua`.

```lua
assert(loadstring(readfile("vichop_searcher_v2.lua")))()
-- Use vichop_killer_v2.lua in the killer session.
```

`config.example.lua` shows the optional `VICHOP_CONFIG` alternative. Each phone needs its own token. Use a publishable project key; administrator keys and account credentials do not belong in client scripts. If an executor's autoexecute folder already starts a manually installed role on every join, disable `queueOnTeleport` in that manual configuration and keep one continuation mechanism.

## Recovery and validation

| Symptom | Action |
| --- | --- |
| Setup network timeout | Execute the same private loader again; it reuses the saved identity and token. |
| `unauthorized_setup` | Check that role enrollment is enabled and use the current owner loader. |
| `device_disabled` | The device was revoked; restore access through the administrator. |
| `token_mismatch` | Restore the original account identity file and token; enrollment cannot overwrite an existing credential. |
| Missing executor capability | Enable file/HTTPS access or use an executor supporting queue-on-teleport. |
| Script stops after teleport | Re-execute the loader and check queue support and file access. |
| Roblox freezes or exits | Reopen Roblox, join the game, and execute the loader again. Lua cannot recover a frozen or exited process. |
| No destination available | Allow candidate discovery to refill and honor shared Roblox throttling. |
| Claim or reservation lost | Let the controller reconcile or obtain new work. |

Account configuration uses `vichop_config_<RobloxUserId>.json`; installer identities use `vichop_device_<role>_<RobloxUserId>.json`; resume state uses `vichop_<role>_resume_<RobloxUserId>.json`. These files and their `.tmp` copies are private credentials or recovery state. Preserve them across restarts.

Start a searcher and killer and observe an exact-server hop, target publication, departure acknowledgement, exclusive killer claim, and continuation after teleport. A reported kill needs a real death signal or verified reward evidence. Automated checks cover coordination, enrollment and Lua recovery but do not prove live gameplay outcomes. Record live observations separately and measure Supabase usage before expanding a continuously running fleet.

## Killer feature settings

After loading, select SETTINGS at the top right. Combat switches between Fly above and Walk in field. Nectar saving lets you choose a nectar, planter, compatible field and either a two-hour timer, 100% growth or whichever comes first. Enable nectar saving after choosing; it starts OFF to preserve existing planter work. Dark flame conversion requires Dark Scythe. AFK low quality starts ON for both roles. Settings persist per account; Fleet PAUSED/RUNNING controls the killer while keeping the panel available. See [features](features.md) for details.

## Unified loader and room key

Use one paste-ready line from `.local/loaders/vichop_loadstring.lua` on every account. The UI opens on `Room & accounts`: choose `Main account` or `Searcher`, enter the same 3–64 character room key on all accounts, then apply the role. Main publishes search filters and receives the target; Searchers report finds and can stay in the server until Main arrives. The room key is a fleet identifier, not a password, but keep it private enough that unrelated accounts do not join the room. Existing role URLs remain aliases; the unified loader is the maintained path.
