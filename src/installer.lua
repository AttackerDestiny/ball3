-- Private role loaders call this once. Teleports use the installed local bundle.
return function(settings, source, buildId)
    assert(game.PlaceId == 1537690962, "[Vichop] Join Bee Swarm Simulator first")
    local env = type(getgenv) == "function" and getgenv() or _G
    local http, players = game:GetService("HttpService"), game:GetService("Players")
    local deadline = os.clock() + 30
    while not players.LocalPlayer and os.clock() < deadline do task.wait(0.1) end
    local player = assert(players.LocalPlayer, "[Vichop] Local player did not load; execute the loader again")
    local role, userId = settings.role, tostring(players.LocalPlayer.UserId)
    assert(role == "searcher" or role == "killer", "[Vichop] Invalid loader role")
    local runtime = env["__VICHOP_" .. role:upper() .. "_RUNTIME"]
    if runtime and runtime.active and runtime.buildId == buildId and runtime.state ~= "ERROR"
        and type(runtime.alive) == "function" and runtime:alive() then
        return nil, "already_running"
    end
    local lockKey = "__VICHOP_INSTALL_" .. role:upper()
    if env[lockKey] then return nil, "install_in_progress" end
    local lock = {}; env[lockKey] = lock
    local ok, result = pcall(function()
        assert(type(readfile) == "function" and type(writefile) == "function",
            "[Vichop] Enable executor file access for automatic teleport recovery")
        local queue = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)
            or (fluxus and fluxus.queue_on_teleport)
        local opiumware = false
        for _, identify in pairs({identifyexecutor, getexecutorname}) do
            if type(identify) == "function" then
                local identified, name = pcall(identify)
                if identified and type(name) == "string" and name:lower():find("opiumware", 1, true) then
                    opiumware = true
                end
            end
        end
        assert(opiumware or type(queue) == "function",
            "[Vichop] This executor needs queue_on_teleport for automatic continuation")
        local transport = request or http_request or (syn and syn.request)
        assert(type(transport) == "function", "[Vichop] Executor HTTPS requests are unavailable")
        local function read(path)
            local good, raw = pcall(readfile, path)
            if not good or type(raw) ~= "string" then return nil end
            local decoded, data = pcall(http.JSONDecode, http, raw)
            return decoded and type(data) == "table" and data or nil
        end
        local function save(path, data)
            local raw = http:JSONEncode(data)
            -- Preserve the complete identity before enrollment so retries use the same token.
            assert(pcall(writefile, path .. ".tmp", raw), "[Vichop] Cannot save executor files")
            assert(pcall(writefile, path, raw), "[Vichop] Cannot save executor files")
        end
        local function rpc(name, body)
            local encoded = http:JSONEncode(body)
            for attempt = 1, 4 do
                local completed, sent, response = false, false, nil
                task.spawn(function()
                    sent, response = pcall(transport, {Url = settings.url .. "/rest/v1/rpc/" .. name,
                        Method = "POST", Headers = {["Content-Type"] = "application/json", apikey = settings.key},
                        Body = encoded, Timeout = 10})
                    completed = true
                end)
                local untilClock = os.clock() + 10
                repeat task.wait(0.05) until completed or os.clock() >= untilClock
                local status = sent and type(response) == "table"
                    and tonumber(response.StatusCode or response.status_code or response.Status) or 0
                if completed and status >= 200 and status < 300 then
                    local decoded, data = pcall(http.JSONDecode, http, response.Body or response.body or "")
                    if decoded and type(data) == "table" and type(data.ok) == "boolean" then return data end
                elseif completed and status >= 400 and status < 500 and status ~= 408 and status ~= 429 then
                    error("[Vichop] Setup HTTP " .. status .. "; execute the latest loader", 0)
                end
                if attempt < 4 then task.wait(math.min(4, attempt)) end
            end
            error("[Vichop] Setup network timeout; execute the loader again", 0)
        end
        local configPath = "vichop_config_" .. userId .. ".json"
        local identityPath = "vichop_device_" .. role .. "_" .. userId .. ".json"
        local identity = read(identityPath) or read(identityPath .. ".tmp")
        if not identity then
            identity = {deviceId = http:GenerateGUID(false), userId = userId, role = role,
                token = http:GenerateGUID(false) .. http:GenerateGUID(false)}
            save(identityPath, identity)
        end
        assert(identity.role == role and identity.userId == userId and type(identity.deviceId) == "string"
            and type(identity.token) == "string" and #identity.token >= 32,
            "[Vichop] Saved device identity is damaged; restore its .tmp file")
        local enrolled = rpc("vichop_enroll", {p_setup_key = settings.setupKey, p_role = role,
            p_device_id = identity.deviceId, p_user_id = userId, p_token = identity.token})
        assert(enrolled.ok, "[Vichop] Automatic setup refused: " .. tostring(enrolled.error))
        local config = read(configPath) or read(configPath .. ".tmp") or {}
        if config.role and config.role ~= role then config = {} end
        config.url, config.key, config.token, config.role = settings.url, settings.key, identity.token, role
        config.scanSeconds, config.pollSeconds = tonumber(config.scanSeconds) or 1, tonumber(config.pollSeconds) or 1
        config.minimumHopSeconds = tonumber(config.minimumHopSeconds) or 4
        config.queueOnTeleport, config.continuation = not opiumware, opiumware and "autoexec" or "queue"
        config.buildId = buildId
        local sourceFile = "vichop_" .. role .. "_v2.lua"
        assert(pcall(writefile, sourceFile .. ".tmp", source), "[Vichop] Cannot save role script")
        assert(pcall(writefile, sourceFile, source), "[Vichop] Cannot save role script")
        if opiumware then
            -- Avoid native queued continuation while investigating Opiumware's teleport deadlocks.
            -- This single dispatcher reads the account's private local config;
            -- both roles share it and it contains no credentials or downloads.
            local dispatcher = [==[-- Vichop account dispatcher; installed automatically by the role loader.
if game.PlaceId ~= 1537690962 then return end
task.spawn(function()
    local config
    local ok, reason = pcall(function()
        local players, http = game:GetService("Players"), game:GetService("HttpService")
        local deadline = os.clock() + 30
        while not players.LocalPlayer and os.clock() < deadline do task.wait(0.1) end
        if not players.LocalPlayer then error("Local player unavailable") end
        local function readConfig(path)
            local good, raw = pcall(readfile, path)
            if not good or type(raw) ~= "string" then return nil end
            local decoded, value = pcall(http.JSONDecode, http, raw)
            return decoded and type(value) == "table" and value or nil
        end
        local path = "vichop_config_" .. tostring(players.LocalPlayer.UserId) .. ".json"
        config = readConfig(path) or readConfig(path .. ".tmp")
        if not config then return end
        if config.role ~= "searcher" and config.role ~= "killer" then error("Saved role is invalid") end
        config.queueOnTeleport, config.continuation = false, "autoexec"
        local sourcePath = "vichop_" .. config.role .. "_v2.lua"
        local found, source = pcall(readfile, sourcePath)
        if not found or type(source) ~= "string" or source == "" then found, source = pcall(readfile, sourcePath .. ".tmp") end
        assert(found and type(source) == "string" and source ~= "", "Saved role source unavailable")
        local run, syntaxError = loadstring(source)
        assert(run, syntaxError)
        local env = type(getgenv) == "function" and getgenv() or _G
        env.VICHOP_CONFIG = config
        run()
    end)
    if not ok then
        local detail = tostring(reason)
        for _, value in pairs(type(config) == "table" and {config.token, config.key, config.webhookUrl} or {}) do
            if type(value) == "string" and value ~= "" then detail = detail:gsub(value:gsub("(%W)", "%%%1"), "[redacted]") end
        end
        warn("[Vichop] Autoexecute failed: " .. detail:sub(1, 400))
    end
end)
]==]
            local path = "../autoexec/vichop.lua"
            local written = pcall(writefile, path, dispatcher)
            local verified, saved = pcall(readfile, path)
            local installed = written and verified and saved == dispatcher
            if not installed then
                -- The host helper verifies the external autoexec file before
                -- writing this exact dispatcher into the sandboxed workspace.
                local marked, marker = pcall(readfile, "vichop_autoexec_installed.lua")
                installed = marked and marker == dispatcher
            end
            assert(installed,
                "[Vichop] Cannot install Opiumware autoexecute; run the local Opiumware setup helper and execute again")
        end
        save(configPath, config)
        -- Core switches an old runtime only after configuration and files are ready.
        env.VICHOP_CONFIG = config
        return config
    end)
    if env[lockKey] == lock then env[lockKey] = nil end
    if not ok then error(result, 0) end
    return result
end
