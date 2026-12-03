-- Track only Workspace.Monsters and its direct models; never scan the whole game.
local Monsters = {}

function Monsters.new(ctx)
    local watcher = {container = nil, model = nil, humanoid = nil, level = nil, listeners = {}, watched = {}, nextScan = 0}
    local serial = 0
    local function key() serial = serial + 1; return "monsters:" .. tostring(serial) end
    local function live(model)
        if not model:IsA("Model") then return nil end
        local kind = model:FindFirstChild("MonsterType")
        local name = kind and kind.Value or model.Name
        if not string.find(string.lower(tostring(name)), "vicious bee", 1, true) then return nil end
        local humanoid = model:FindFirstChildOfClass("Humanoid")
        if not humanoid or humanoid.Health <= 0 then return nil end
        local levelObject = model:FindFirstChild("Level", true)
        local level = tonumber(levelObject and levelObject.Value) or tonumber(model:GetAttribute("Level"))
            or tonumber(model.Name:match("[Ll]evel%s*(%d+)")) or tonumber(model.Name:match("[Ll]vl%s*(%d+)"))
        return humanoid, level
    end
    local function refresh()
        local model, humanoid, level
        if watcher.container then
            for _, candidate in ipairs(watcher.container:GetChildren()) do
                local health, foundLevel = live(candidate)
                if health then model, humanoid, level = candidate, health, foundLevel; break end
            end
        end
        local changed = watcher.model ~= model or watcher.humanoid ~= humanoid
        watcher.model, watcher.humanoid, watcher.level = model, humanoid, level
        if changed then for _, callback in ipairs(watcher.listeners) do pcall(callback, model, humanoid, level) end end
    end
    local function unwatch(model)
        for _, name in ipairs(watcher.watched[model] or {}) do ctx:disconnect(name) end
        watcher.watched[model] = nil
    end
    local function watch(model)
        if watcher.watched[model] then return end
        local names = {}
        watcher.watched[model] = names
        local function bind(signal, callback)
            local name = key(); table.insert(names, name); ctx:connect(name, signal, callback or refresh)
        end
        local bound = {}
        local function watchPart(part)
            if bound[part] then return end
            if part:IsA("Humanoid") then bound[part] = true; bind(part.HealthChanged)
            elseif part.Name == "MonsterType" and part:IsA("ValueBase") then
                bound[part] = true; bind(part.Changed)
            end
        end
        bind(model.ChildAdded, function(part) watchPart(part); refresh() end)
        bind(model.ChildRemoved)
        bind(model:GetPropertyChangedSignal("Name"))
        for _, part in ipairs(model:GetChildren()) do watchPart(part) end
    end
    local function bindContainer(container)
        if watcher.container == container then return end
        ctx:disconnect("monsters:added"); ctx:disconnect("monsters:removed")
        for model in pairs(watcher.watched) do unwatch(model) end
        watcher.container = container
        if container then
            for _, model in ipairs(container:GetChildren()) do watch(model) end
            ctx:connect("monsters:added", container.ChildAdded, function(model) watch(model); refresh() end)
            ctx:connect("monsters:removed", container.ChildRemoved, function(model) unwatch(model); refresh() end)
        end
        refresh()
    end
    ctx:connect("monsters:workspace:add", workspace.ChildAdded, function(child)
        if child.Name == "Monsters" then bindContainer(child) end
    end)
    ctx:connect("monsters:workspace:remove", workspace.ChildRemoved, function(child)
        if child == watcher.container then bindContainer(nil) end
    end)
    bindContainer(workspace:FindFirstChild("Monsters"))
    function watcher:get()
        if self.model and self.model.Parent and self.humanoid and self.humanoid.Parent and self.humanoid.Health > 0 then
            return self.model, self.humanoid, self.level
        end
        if os.clock() >= self.nextScan then self.nextScan = os.clock() + 0.2; refresh() end
        return self.model, self.humanoid, self.level
    end
    function watcher:onChanged(callback) table.insert(self.listeners, callback) end
    function watcher:ready() return self.container ~= nil end
    function watcher:destroy()
        bindContainer(nil)
        ctx:disconnect("monsters:workspace:add"); ctx:disconnect("monsters:workspace:remove")
        self.listeners = {}
    end
    ctx:addCleanup(function() watcher:destroy() end)
    return watcher
end

return Monsters
