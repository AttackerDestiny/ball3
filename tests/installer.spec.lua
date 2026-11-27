-- Run with: lua tests/installer.spec.lua
-- No real credentials, network or executor files are used.
local function clone(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do out[key] = clone(item) end
    return out
end

local function fixture(handler)
    local clock, serial, jsonSerial, taskSerial = 0, 0, 0, 0
    local queue, registry, files, calls, writes, env, warnings = {}, {}, {}, {}, {}, {}, {}
    local task = {}
    function task.spawn(fn, ...)
        taskSerial = taskSerial + 1
        local co = coroutine.create(fn)
        table.insert(queue, {co = co, wake = clock, args = {...}, serial = taskSerial})
        return co
    end
    function task.wait(delay) return coroutine.yield(delay or 0) end
    local http = {
        JSONEncode = function(_, value)
            jsonSerial = jsonSerial + 1
            local raw = "json-" .. jsonSerial
            registry[raw] = clone(value)
            return raw
        end,
        JSONDecode = function(_, raw)
            assert(registry[raw], "invalid JSON")
            return clone(registry[raw])
        end,
        GenerateGUID = function()
            serial = serial + 1
            return string.format("00000000-0000-0000-0000-%012d", serial)
        end,
    }
    local players = {LocalPlayer = {UserId = 123}}
    local f = {http = http, players = players, env = env, files = files, calls = calls, writes = writes,
        task = task, failWrites = {}, warnings = warnings, now = function() return clock end}
    local sandbox = setmetatable({
        game = {PlaceId = 1537690962, JobId = "server-a", GetService = function(_, name)
            if name == "HttpService" then return http end
            if name == "Players" then return players end
            error("unexpected service " .. tostring(name))
        end},
        os = {clock = function() return clock end}, task = task, getgenv = function() return env end,
        queue_on_teleport = function() error("installer must not queue a teleport") end,
        queueonteleport = false, syn = false, fluxus = false, http_request = false,
        identifyexecutor = false, getexecutorname = false,
        warn = function(message) table.insert(warnings, message) end,
        request = function(options)
            table.insert(calls, clone(options))
            if handler then return handler(options, http, task, #calls, f) end
            return {StatusCode = 200, Body = http:JSONEncode({ok = true})}
        end,
        readfile = function(path) assert(files[path], "missing file"); return files[path] end,
        writefile = function(path, raw)
            assert(not f.failWrites[path], "simulated disk error")
            files[path] = raw
            table.insert(writes, {path = path, raw = raw})
        end,
    }, {__index = _G})
    f.sandbox = sandbox
    sandbox.loadstring = function(source) return load(source, "saved-role", "t", sandbox) end
    f.install = assert(loadfile("src/installer.lua", "t", sandbox))()
    function f.settings(role)
        return {url = "https://example.supabase.co", key = "sb_publishable_demo",
            setupKey = "private-test-setup-key", role = role or "searcher"}
    end
    function f.read(path) return http:JSONDecode(assert(files[path], "file not saved: " .. path)) end
    function f.run(callback, maxTime)
        local main = task.spawn(callback)
        local steps = 0
        while coroutine.status(main) ~= "dead" do
            table.sort(queue, function(a, b)
                if a.wake == b.wake then return a.serial < b.serial end
                return a.wake < b.wake
            end)
            local item = assert(table.remove(queue, 1), "scheduler ran out of work")
            clock = item.wake
            assert(clock <= (maxTime or 60), "test exceeded simulated deadline")
            local ok, delay = coroutine.resume(item.co, table.unpack(item.args or {}))
            assert(ok, delay)
            if coroutine.status(item.co) ~= "dead" then
                item.wake, item.args = clock + (delay or 0), nil
                table.insert(queue, item)
            end
            steps = steps + 1
            assert(steps < 10000, "scheduler stalled")
        end
    end
    return f
end

local total = 0
local function test(name, fn) fn(); total = total + 1; print("ok " .. total .. " - " .. name) end

test("fresh loader persists identity before enrolling and installs complete local recovery files", function()
    local f = fixture(function(options, http, _, _, current)
        local body = http:JSONDecode(options.Body)
        local identity = current.read("vichop_device_searcher_123.json")
        assert(current.files["vichop_device_searcher_123.json.tmp"])
        assert(identity.token == body.p_token and identity.deviceId == body.p_device_id)
        assert(body.p_role == "searcher" and body.p_user_id == "123")
        assert(body.p_setup_key == "private-test-setup-key")
        assert(options.Url == "https://example.supabase.co/rest/v1/rpc/vichop_enroll")
        assert(options.Method == "POST" and options.Headers.apikey == "sb_publishable_demo")
        assert(not options.Headers.Authorization and options.Timeout == 10)
        assert(current.env.VICHOP_CONFIG == nil, "runtime config became visible before enrollment")
        return {StatusCode = 200, Body = http:JSONEncode({ok = true})}
    end)
    f.run(function()
        local config = assert(f.install(f.settings(), "return 'standalone role source'", "build-a"))
        local saved = f.read("vichop_config_123.json")
        assert(saved.token == config.token and #saved.token >= 32)
        assert(saved.role == "searcher" and saved.queueOnTeleport and saved.buildId == "build-a")
        assert(saved.scanSeconds == 1 and saved.pollSeconds == 1 and saved.setupKey == nil)
        assert(f.files["vichop_config_123.json.tmp"])
        assert(f.files["vichop_searcher_v2.lua"] == "return 'standalone role source'")
        assert(f.files["vichop_searcher_v2.lua.tmp"] == f.files["vichop_searcher_v2.lua"])
        assert(f.env.VICHOP_CONFIG == config and not f.env.__VICHOP_INSTALL_SEARCHER)
        assert(#f.calls == 1)
    end)
end)

test("network retries reuse exactly the persisted identity and enrollment request", function()
    local f = fixture(function(_, http, _, attempt)
        if attempt == 1 then return {StatusCode = 503, Body = "unavailable"} end
        if attempt == 2 then return {StatusCode = 429, Body = "slow down"} end
        return {StatusCode = 200, Body = http:JSONEncode({ok = true})}
    end)
    f.run(function()
        local config = assert(f.install(f.settings(), "source-a", "build-a"))
        assert(#f.calls == 3 and f.calls[1].Body == f.calls[2].Body and f.calls[2].Body == f.calls[3].Body)
        assert(config.token == f.read("vichop_device_searcher_123.json").token)
        assert(f.now() >= 3 and f.now() < 3.3)
        local identityWrites = 0
        for _, write in ipairs(f.writes) do
            if write.path:find("vichop_device_", 1, true) then identityWrites = identityWrites + 1 end
        end
        assert(identityWrites == 2, "retry generated or rewrote its identity")
    end)
end)

test("repeated installs preserve identity while accounts and roles receive distinct identities", function()
    local f = fixture()
    f.run(function()
        local first = assert(f.install(f.settings(), "source-a", "build-a"))
        local repeated = assert(f.install(f.settings(), "source-b", "build-b"))
        assert(first.token == repeated.token and repeated.buildId == "build-b")
        local a, b = f.http:JSONDecode(f.calls[1].Body), f.http:JSONDecode(f.calls[2].Body)
        assert(a.p_device_id == b.p_device_id and a.p_token == b.p_token)
        local killer = assert(f.install(f.settings("killer"), "killer-source", "build-b"))
        assert(killer.token ~= first.token and f.files["vichop_killer_v2.lua"] == "killer-source")
        f.players.LocalPlayer.UserId = 456
        local secondAccount = assert(f.install(f.settings(), "source-c", "build-b"))
        assert(secondAccount.token ~= first.token)
        assert(f.read("vichop_device_searcher_123.json").token == first.token)
        assert(f.read("vichop_device_searcher_456.json").token == secondAccount.token)
        assert(f.read("vichop_config_456.json").token == secondAccount.token)
    end)
end)

test("healthy duplicate skips setup while a new build installs before replacing the old runtime", function()
    local f = fixture()
    local runtime = {active = true, state = "SEARCHING", buildId = "build-a", alive = function() return true end}
    f.env.__VICHOP_SEARCHER_RUNTIME = runtime
    f.run(function()
        local duplicate, reason = f.install(f.settings(), "same-source", "build-a")
        assert(not duplicate and reason == "already_running" and #f.calls == 0 and #f.writes == 0)
        local config = assert(f.install(f.settings(), "updated-source", "build-b"))
        assert(config.buildId == "build-b" and #f.calls == 1)
        assert(f.env.__VICHOP_SEARCHER_RUNTIME == runtime and runtime.active)
        assert(f.files["vichop_searcher_v2.lua"] == "updated-source")
        runtime.state = "ERROR"
        assert(f.install(f.settings(), "restart-source", "build-a"))
        assert(#f.calls == 2, "failed runtimes must remain restartable")
    end)
end)

test("overlapping loaders share the install lock and release it after completion", function()
    local duplicateReason, installed
    local f = fixture(function(_, http, task)
        task.wait(0.3)
        return {StatusCode = 200, Body = http:JSONEncode({ok = true})}
    end)
    f.run(function()
        f.task.spawn(function() installed = f.install(f.settings(), "source-a", "build-a") end)
        f.task.wait(0.1)
        local duplicate
        duplicate, duplicateReason = f.install(f.settings(), "source-b", "build-a")
        assert(not duplicate and duplicateReason == "install_in_progress")
        f.task.wait(0.5)
        assert(installed and #f.calls == 1 and not f.env.__VICHOP_INSTALL_SEARCHER)
        assert(f.files["vichop_searcher_v2.lua"] == "source-a")
    end)
end)

test("semantic refusal leaves the identity recoverable and clears the install lock", function()
    local refused = true
    local f = fixture(function(_, http)
        return {StatusCode = 200, Body = http:JSONEncode(refused and {ok = false, error = "setup_disabled"} or {ok = true})}
    end)
    f.run(function()
        local ok, reason = pcall(f.install, f.settings(), "source-a", "build-a")
        assert(not ok and tostring(reason):find("Automatic setup refused: setup_disabled", 1, true))
        assert(#f.calls == 1 and not f.env.__VICHOP_INSTALL_SEARCHER and not f.env.VICHOP_CONFIG)
        assert(not f.files["vichop_config_123.json"] and not f.files["vichop_searcher_v2.lua"])
        local token = f.read("vichop_device_searcher_123.json").token
        refused = false
        assert(f.install(f.settings(), "source-a", "build-a").token == token)
        assert(#f.calls == 2)
    end)
end)

test("permanent HTTP refusal fails once while a hanging executor has a bounded retry deadline", function()
    local f = fixture(function() return {StatusCode = 401, Body = "unauthorized"} end)
    f.run(function()
        local ok, reason = pcall(f.install, f.settings(), "source-a", "build-a")
        assert(not ok and tostring(reason):find("Setup HTTP 401", 1, true))
        assert(#f.calls == 1 and not f.env.__VICHOP_INSTALL_SEARCHER)
    end)
    f = fixture(function(_, http, task)
        task.wait(100) -- Native request ignores its Timeout option.
        return {StatusCode = 200, Body = http:JSONEncode({ok = true})}
    end)
    f.run(function()
        local ok, reason = pcall(f.install, f.settings(), "source-a", "build-a")
        assert(not ok and tostring(reason):find("Setup network timeout", 1, true))
        assert(#f.calls == 4 and f.now() >= 46 and f.now() < 46.3)
        assert(not f.env.__VICHOP_INSTALL_SEARCHER and not f.env.VICHOP_CONFIG)
    end)
end)

test("interrupted identity write recovers its staged token before any enrollment", function()
    local f = fixture()
    f.failWrites["vichop_device_searcher_123.json"] = true
    f.run(function()
        local ok, reason = pcall(f.install, f.settings(), "source-a", "build-a")
        assert(not ok and tostring(reason):find("Cannot save executor files", 1, true))
        assert(#f.calls == 0 and not f.env.__VICHOP_INSTALL_SEARCHER)
        local token = f.read("vichop_device_searcher_123.json.tmp").token
        f.failWrites["vichop_device_searcher_123.json"] = nil
        assert(f.install(f.settings(), "source-a", "build-a").token == token)
        assert(f.http:JSONDecode(f.calls[1].Body).p_token == token)
    end)
end)

test("source write failure preserves the previous runtime configuration and permits repair", function()
    local f = fixture()
    local previous = {role = "searcher", token = "old-config"}
    f.env.VICHOP_CONFIG = previous
    f.failWrites["vichop_searcher_v2.lua"] = true
    f.run(function()
        local ok, reason = pcall(f.install, f.settings(), "source-a", "build-a")
        assert(not ok and tostring(reason):find("Cannot save role script", 1, true))
        assert(not f.env.__VICHOP_INSTALL_SEARCHER and f.env.VICHOP_CONFIG == previous)
        local token = f.read("vichop_device_searcher_123.json").token
        f.failWrites["vichop_searcher_v2.lua"] = nil
        assert(f.install(f.settings(), "source-a", "build-a").token == token)
        assert(f.env.VICHOP_CONFIG ~= previous)
    end)
end)

test("missing executor APIs stop before enrollment and supported queue aliases are detected", function()
    for _, missing in ipairs({"readfile", "writefile", "queue_on_teleport", "request"}) do
        local f = fixture()
        f.sandbox[missing] = false
        f.run(function()
            local ok = pcall(f.install, f.settings(), "source-a", "build-a")
            assert(not ok and #f.calls == 0 and not f.env.__VICHOP_INSTALL_SEARCHER, missing)
        end)
    end
    for _, alias in ipairs({"queueonteleport", "syn", "fluxus"}) do
        local f = fixture()
        f.sandbox.queue_on_teleport = false
        if alias == "queueonteleport" then f.sandbox[alias] = function() end
        else f.sandbox[alias] = {queue_on_teleport = function() end} end
        f.run(function() assert(f.install(f.settings(), "source-a", "build-a")) end)
    end
end)

test("damaged identity is refused instead of silently replacing its enrolled credential", function()
    local f = fixture()
    f.files["vichop_device_searcher_123.json"] = f.http:JSONEncode({role = "killer", userId = "123",
        deviceId = "previous-device", token = string.rep("x", 64)})
    f.run(function()
        local ok, reason = pcall(f.install, f.settings(), "source-a", "build-a")
        assert(not ok and tostring(reason):find("Saved device identity is damaged", 1, true))
        assert(#f.calls == 0 and #f.writes == 0 and not f.env.__VICHOP_INSTALL_SEARCHER)
    end)
end)

test("Opiumware installs and verifies a queue-free dispatcher without requiring a queue API", function()
    local f = fixture()
    f.sandbox.identifyexecutor = function() return "OpiumwareMac", "test" end
    f.sandbox.queue_on_teleport = false
    f.run(function()
        local config = assert(f.install(f.settings(), "return 'searcher'", "build-a"))
        assert(config.queueOnTeleport == false and config.continuation == "autoexec")
        local saved = f.read("vichop_config_123.json")
        assert(saved.queueOnTeleport == false and saved.continuation == "autoexec")
        local dispatcher = assert(f.files["../autoexec/vichop.lua"])
        assert(load(dispatcher, "autoexec", "t", f.sandbox))
        assert(not dispatcher:find(config.token, 1, true))
        assert(not dispatcher:find(f.settings().setupKey, 1, true))
        assert(not dispatcher:find("https://", 1, true))
        assert(not f.env.__VICHOP_INSTALL_SEARCHER)
    end)
end)

test("one autoexecute dispatcher selects either account role and disables legacy queue settings", function()
    local f = fixture()
    f.sandbox.getexecutorname = function() return "OPIUMWAREmac" end
    f.run(function()
        local searcher = assert(f.install(f.settings(), "getgenv().lastRole = 'searcher'", "build-a"))
        local dispatcher = f.files["../autoexec/vichop.lua"]
        f.players.LocalPlayer.UserId = 456
        local killer = assert(f.install(f.settings("killer"), "getgenv().lastRole = 'killer'", "build-a"))
        assert(f.files["../autoexec/vichop.lua"] == dispatcher)
        local networkCalls = #f.calls
        f.sandbox.request = function() error("autoexecute must not download or enroll") end
        f.env.VICHOP_CONFIG, f.env.lastRole = nil, nil
        assert(load(dispatcher, "autoexec", "t", f.sandbox))()
        f.task.wait(0.1)
        assert(f.env.lastRole == "killer" and f.env.VICHOP_CONFIG.token == killer.token)
        f.players.LocalPlayer.UserId = 123
        local legacy = f.read("vichop_config_123.json")
        legacy.queueOnTeleport, legacy.continuation = true, nil
        f.files["vichop_config_123.json"] = f.http:JSONEncode(legacy)
        assert(load(dispatcher, "autoexec", "t", f.sandbox))()
        f.task.wait(0.1)
        assert(f.env.lastRole == "searcher" and f.env.VICHOP_CONFIG.token == searcher.token)
        assert(f.env.VICHOP_CONFIG.queueOnTeleport == false and f.env.VICHOP_CONFIG.continuation == "autoexec")
        assert(#f.calls == networkCalls and #f.warnings == 0)
    end)
end)

test("blocked or unverified Opiumware autoexecute fails without changing the old runtime config", function()
    for _, failure in ipairs({"write", "readback"}) do
        local f = fixture()
        f.sandbox.identifyexecutor = function() return "OpiumwareMac" end
        local previous = {role = "searcher", token = "previous-token", webhookUrl = "https://example.test/hook"}
        f.env.VICHOP_CONFIG = previous
        f.files["vichop_config_123.json"] = f.http:JSONEncode(previous)
        if failure == "write" then f.failWrites["../autoexec/vichop.lua"] = true
        else
            local read = f.sandbox.readfile
            f.sandbox.readfile = function(path)
                if path == "../autoexec/vichop.lua" then return "wrong contents" end
                return read(path)
            end
        end
        f.run(function()
            local ok, reason = pcall(f.install, f.settings(), "source-a", "build-a")
            assert(not ok and tostring(reason):find("Cannot install Opiumware autoexecute", 1, true))
            assert(f.env.VICHOP_CONFIG == previous and not f.env.__VICHOP_INSTALL_SEARCHER)
            assert(f.read("vichop_config_123.json").token == "previous-token")
            assert(#f.calls == 1)
        end)
    end
end)

test("autoexecute recovers staged config and source, skips unrelated accounts, and reports failures privately", function()
    local f = fixture()
    f.sandbox.identifyexecutor = function() return "OpiumwareMac" end
    f.run(function()
        local config = assert(f.install(f.settings(), "getgenv().lastRole = 'searcher'", "build-a"))
        local dispatcher = f.files["../autoexec/vichop.lua"]
        f.files["vichop_config_123.json"], f.files["vichop_searcher_v2.lua"] = nil, nil
        assert(load(dispatcher, "autoexec", "t", f.sandbox))()
        f.task.wait(0.1)
        assert(f.env.lastRole == "searcher")
        f.players.LocalPlayer.UserId = 999
        f.env.lastRole = nil
        assert(load(dispatcher, "autoexec", "t", f.sandbox))()
        f.task.wait(0.1)
        assert(f.env.lastRole == nil and #f.warnings == 0)
        f.players.LocalPlayer.UserId = 123
        f.files["vichop_searcher_v2.lua.tmp"] = "error(getgenv().VICHOP_CONFIG.token)"
        assert(load(dispatcher, "autoexec", "t", f.sandbox))()
        f.task.wait(0.1)
        assert(#f.warnings == 1 and f.warnings[1]:find("Autoexecute failed", 1, true))
        assert(not f.warnings[1]:find(config.token, 1, true) and f.warnings[1]:find("[redacted]", 1, true))
    end)
end)

test("installer preserves saved role options while refreshing backend credentials and continuation", function()
    local f = fixture()
    f.files["vichop_config_123.json"] = f.http:JSONEncode({role = "searcher", scanSeconds = 1.5,
        minimumHopSeconds = 6, httpTimeoutSeconds = 7, webhookUrl = "https://example.test/hook",
        url = "https://old.example.test", token = "old-token", queueOnTeleport = false})
    f.run(function()
        local config = assert(f.install(f.settings(), "source-a", "build-a"))
        assert(config.scanSeconds == 1.5 and config.minimumHopSeconds == 6 and config.httpTimeoutSeconds == 7)
        assert(config.webhookUrl == "https://example.test/hook" and config.url == f.settings().url)
        assert(config.token ~= "old-token" and config.queueOnTeleport and config.continuation == "queue")
    end)
end)

test("host-verified exact dispatcher marker enables Opiumware autoexecute when parent paths are blocked", function()
    local f = fixture()
    f.sandbox.identifyexecutor = function() return "OpiumwareMac" end
    f.sandbox.queue_on_teleport = false
    f.run(function()
        assert(f.install(f.settings(), "source-a", "build-a"))
        local dispatcher = assert(f.files["../autoexec/vichop.lua"])
        f.failWrites["../autoexec/vichop.lua"] = true
        f.files["../autoexec/vichop.lua"] = nil
        f.files["vichop_autoexec_installed.lua"] = dispatcher
        local config = assert(f.install(f.settings(), "source-b", "build-b"))
        assert(config.continuation == "autoexec" and config.queueOnTeleport == false)
        assert(f.read("vichop_config_123.json").buildId == "build-b")
        assert(not f.env.__VICHOP_INSTALL_SEARCHER)
    end)
end)

test("stale or mismatched host dispatcher marker cannot authorize Opiumware continuation", function()
    local f = fixture()
    f.sandbox.identifyexecutor = function() return "OpiumwareMac" end
    f.run(function()
        local previous = assert(f.install(f.settings(), "source-a", "build-a"))
        f.files["vichop_autoexec_installed.lua"] = f.files["../autoexec/vichop.lua"] .. "\n-- stale"
        f.failWrites["../autoexec/vichop.lua"] = true
        f.files["../autoexec/vichop.lua"] = nil
        local ok, reason = pcall(f.install, f.settings(), "source-b", "build-b")
        assert(not ok and tostring(reason):find("Cannot install Opiumware autoexecute", 1, true))
        assert(f.env.VICHOP_CONFIG == previous and not f.env.__VICHOP_INSTALL_SEARCHER)
        assert(f.read("vichop_config_123.json").buildId == "build-a")
    end)
end)

print("Passed " .. total .. " automatic installer tests")
