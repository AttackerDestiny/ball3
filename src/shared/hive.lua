-- Hive approach owns its tween and character changes until verification ends.
local Hive = {}

local function owned(ctx)
    local platforms = workspace:FindFirstChild("HivePlatforms")
    if not platforms then return nil end
    for _, platform in ipairs(platforms:GetChildren()) do
        local reference = platform:FindFirstChild("Hive")
        local hive = reference and reference.Value
        local owner = hive and hive:FindFirstChild("Owner")
        local playerRef = platform:FindFirstChild("PlayerRef")
        if hive and ((owner and owner.Value == ctx.player) or (playerRef and playerRef.Value == ctx.player)) then
            return hive
        end
    end
    return nil
end

local function available(platform, hive)
    if not platform.Parent or not hive.Parent then return false end
    local playerRef, owner, phase = platform:FindFirstChild("PlayerRef"), hive:FindFirstChild("Owner"), hive:FindFirstChild("Phase")
    return playerRef ~= nil and playerRef.Value == nil and (not owner or owner.Value == nil)
        and (not phase or phase.Value == "Idle")
end

local function restore(ctx, record)
    if not record or record.restored then return end
    record.restored = true
    ctx:disconnect("hive:tween")
    ctx:disconnect("hive:part")
    if record.tween then
        -- Disconnect first: a cancellation event must not overwrite success.
        if not record.finished then pcall(record.tween.Cancel, record.tween) end
        pcall(record.tween.Destroy, record.tween)
        record.tween = nil
    end
    if record.root.Parent then
        record.root.Anchored = record.anchored
        record.root.AssemblyLinearVelocity = Vector3.zero
        record.root.AssemblyAngularVelocity = Vector3.zero
    end
    if record.humanoid.Parent then record.humanoid.AutoRotate = record.autoRotate end
    for part, original in pairs(record.collisions) do
        if part.Parent then part.CanCollide = original end
    end
    if ctx._hiveApproach == record then ctx._hiveApproach = nil end
end

local function nearest(ctx, root)
    local platforms = workspace:FindFirstChild("HivePlatforms")
    if not platforms then return nil end
    local best, bestHive, bestPart, distance
    for _, platform in ipairs(platforms:GetChildren()) do
        local reference = platform:FindFirstChild("Hive")
        local hive = reference and reference.Value
        local part = platform:FindFirstChild("Platform")
        if hive and part and part:IsA("BasePart") and available(platform, hive) then
            local delta = (root.Position - part.Position).Magnitude
            if not distance or delta < distance then
                best, bestHive, bestPart, distance = platform, hive, part, delta
            end
        end
    end
    return best, bestHive, bestPart, distance
end

function Hive.claim(ctx)
    if not ctx:alive() then return false end
    if ctx._hiveBusy then
        local untilClock = os.clock() + 7
        while ctx:alive() and ctx._hiveBusy and os.clock() < untilClock do ctx:wait(0.05) end
        return ctx:alive() and owned(ctx) ~= nil
    end
    if owned(ctx) then
        ctx.hiveAttempt = {state = "already_owned", owned = true, remoteFired = false}
        return true
    end
    if ctx._hiveApproach then return false end
    ctx._hiveBusy = true
    if not ctx._hiveCleanupInstalled then
        ctx._hiveCleanupInstalled = true
        ctx:addCleanup(function()
            restore(ctx, ctx._hiveApproach)
            ctx._hiveBusy = false
        end)
    end
    ctx:setStatus("CLAIMING_HIVE", "Preparing bees")
    local started, deadline = os.clock(), os.clock() + 7
    local debug = {state = "waiting", finished = false, remoteFired = false, owned = false}
    ctx.hiveAttempt = debug
    local ok, result = xpcall(function()
        for _ = 1, 2 do
            if not ctx:alive() or os.clock() >= deadline then break end
            if owned(ctx) then return true end
            local model, humanoid, root
            repeat
                model = ctx.player.Character
                humanoid = model and model:FindFirstChildOfClass("Humanoid")
                root = model and model:FindFirstChild("HumanoidRootPart")
                if humanoid and humanoid.Health > 0 and root then break end
                if not ctx:wait(0.05) then return false end
            until os.clock() >= deadline
            if not humanoid or humanoid.Health <= 0 or not root or not ctx:alive() or os.clock() >= deadline then break end
            local platform, hive, part, distance, remote
            -- The character can arrive before the hive models or claim remote.
            -- Wait inside the existing deadline without anchoring an old root.
            repeat
                platform, hive, part, distance = nearest(ctx, root)
                local events = ctx.services.ReplicatedStorage:FindFirstChild("Events")
                remote = events and events:FindFirstChild("ClaimHive")
                if platform and remote and remote:IsA("RemoteEvent") then break end
                debug.state = not platform and "no_available_hive" or "remote_unavailable"
                if not ctx:wait(0.1) then return false end
            until os.clock() >= deadline or ctx.player.Character ~= model or humanoid.Health <= 0
            if not platform or not remote or not remote:IsA("RemoteEvent") or not ctx:alive()
                or os.clock() >= deadline or ctx.player.Character ~= model or humanoid.Health <= 0 then break end
            local record = {character = model, root = root, humanoid = humanoid, anchored = root.Anchored,
                autoRotate = humanoid.AutoRotate, collisions = {}, finished = false}
            ctx._hiveApproach = record
            debug.distance, debug.state = math.floor(distance + 0.5), "approaching"
            local function noclip(item)
                if not item:IsA("BasePart") or record.restored then return end
                if record.collisions[item] == nil then record.collisions[item] = item.CanCollide end
                item.CanCollide = false
            end
            for _, item in ipairs(model:QueryDescendants("BasePart")) do noclip(item) end
            ctx:connect("hive:part", model.DescendantAdded, noclip)
            humanoid.AutoRotate = false
            root.AssemblyLinearVelocity, root.AssemblyAngularVelocity = Vector3.zero, Vector3.zero
            root.Anchored = true
            local duration = math.clamp(distance / math.clamp(tonumber(ctx.config.hiveSpeed) or 90, 25, 150), 0.1, 3)
            record.tween = ctx.services.TweenService:Create(root, TweenInfo.new(duration, Enum.EasingStyle.Linear),
                {CFrame = part.CFrame * CFrame.new(0, 3.25, 0)})
            ctx:connect("hive:tween", record.tween.Completed, function(state)
                if state == Enum.PlaybackState.Completed then record.finished = true end
                debug.playback, debug.finished = tostring(state), record.finished
            end)
            record.tween:Play()
            local untilClock = math.min(deadline, os.clock() + duration + 0.4)
            while ctx:alive() and ctx.player.Character == model and humanoid.Health > 0
                and not record.finished and os.clock() < untilClock do ctx:wait(0.04) end
            ctx:disconnect("hive:tween")
            debug.finished = record.finished
            debug.rootDistance = root.Parent and math.floor((root.Position - part.Position).Magnitude + 0.5) or nil
            if not ctx:alive() then return false end
            if record.finished and root.Parent and ctx.player.Character == model and humanoid.Health > 0
                and debug.rootDistance and debug.rootDistance <= 8 and available(platform, hive) then
                debug.state = "verifying"
                local hiveId = hive:FindFirstChild("HiveID")
                local verifyUntil, nextFire = math.min(deadline, os.clock() + 1.1), 0
                while hiveId and ctx:alive() and ctx.player.Character == model and os.clock() < verifyUntil do
                    if owned(ctx) then restore(ctx, record); return true end
                    if not available(platform, hive) then break end
                    if os.clock() >= nextFire then
                        remote:FireServer(hiveId.Value)
                        debug.remoteFired = true
                        nextFire = os.clock() + 0.35
                    end
                    ctx:wait(0.05)
                end
            else
                debug.state = record.finished and "destination_changed" or "approach_incomplete"
            end
            restore(ctx, record)
            if owned(ctx) then return true end
        end
        return false
    end, function(reason) return tostring(reason) end)
    restore(ctx, ctx._hiveApproach)
    ctx._hiveBusy = false
    debug.elapsed = math.floor((os.clock() - started) * 100) / 100
    debug.owned = ok and result == true
    if debug.owned then debug.state = "owned"
    elseif not ctx:alive() then debug.state = "cancelled"
    elseif not ok then debug.state, debug.error = "error", tostring(result):sub(1, 160)
    elseif debug.state == "verifying" then debug.state = "claim_unconfirmed" end
    return debug.owned
end

return Hive
