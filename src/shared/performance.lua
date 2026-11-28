-- Visual-only AFK preset: retain gameplay objects and do bounded initialization.
local Performance = {}
function Performance.new(ctx)
    local app=ctx.env and ctx.env.__VICHOP_APPLICATION
    if ctx.role~='app' and app and app.performance then ctx.performance=app.performance;return app.performance end
    local self = {enabled = false, originals = setmetatable({}, {__mode = "k"}), count = 0}
    local function set(object, property, value)
        local ok, previous = pcall(function() return object[property] end)
        if not ok or previous == value then return end
        local saved = self.originals[object]
        if not saved then saved = {}; self.originals[object] = saved end
        if saved[property] == nil then saved[property] = previous end
        pcall(function() object[property] = value end)
        self.count = self.count + 1
    end
    local function visual(object)
        if not self.enabled or not object.Parent then return end
        if object:IsA("BasePart") then
            set(object, "CastShadow", false)
            set(object, "Material", Enum.Material.Plastic)
            set(object, "Reflectance", 0)
            local branch = object
            while branch and branch.Parent ~= workspace do branch = branch.Parent end
            if branch and (branch.Name == "Bees" or branch.Name == "Flowers" or branch.Name == "Decorations") then
                set(object, "LocalTransparencyModifier", 1)
            end
        elseif object:IsA("ParticleEmitter") or object:IsA("Trail") or object:IsA("Beam")
            or object:IsA("Smoke") or object:IsA("Fire") or object:IsA("Sparkles") then
            set(object, "Enabled", false)
        elseif object:IsA("PostEffect") then set(object, "Enabled", false)
        elseif object:IsA("Sound") then set(object, "Volume", 0)
        elseif object:IsA("Decal") or object:IsA("Texture") then
            -- Token icons and ability/planter visuals remain discoverable.
            local parent = object
            local protected = false
            while parent and parent ~= workspace do
                if parent.Name == "Collectibles" or parent.Name == "Particles" or parent.Name == "Planters" then protected = true; break end
                parent = parent.Parent
            end
            if not protected then set(object, "Transparency", 1) end
        end
    end
    function self:apply(enabled)
        self.enabled = enabled == true
        ctx:cancel("performance:initial")
        ctx:cancel("performance:flush")
        ctx:disconnect("performance:added"); ctx:disconnect("performance:lighting")
        if not self.enabled then
            for object, props in pairs(self.originals) do
                for property, value in pairs(props) do pcall(function() object[property] = value end) end
            end
            self.originals = setmetatable({}, {__mode = "k"})
            if self.oldFps and type(setfpscap) == "function" then pcall(setfpscap, self.oldFps); self.oldFps = nil end
            return
        end
        local lighting = game:GetService("Lighting")
        set(lighting, "GlobalShadows", false); set(lighting, "FogEnd", 100000)
        local terrain = workspace:FindFirstChildOfClass("Terrain")
        if terrain then
            set(terrain, "WaterWaveSize", 0); set(terrain, "WaterWaveSpeed", 0); set(terrain, "WaterReflectance", 0)
        end
        pcall(function() set(settings().Rendering, "QualityLevel", Enum.QualityLevel.Level01) end)
        pcall(function() set(UserSettings():GetService("UserGameSettings"), "SavedQualityLevel", Enum.SavedQualitySetting.QualityLevel1) end)
        local fps = tonumber(ctx.config.fpsLimit) or 30
        if type(setfpscap) == "function" then
            if not self.oldFps and type(getfpscap) == "function" then local ok,v=pcall(getfpscap); if ok then self.oldFps=v end end
            pcall(setfpscap, math.clamp(fps, 15, 60))
        end
        local pending={};local flushScheduled=false
        local added
        added=function(object)
            pending[object]=true
            if flushScheduled then return end
            flushScheduled=true
            ctx:spawn("performance:flush",function(token)
                -- Run after the game's model-construction callback has returned.
                ctx:wait(.1)
                local batch=pending;pending={}
                local count=0
                for item in pairs(batch)do
                    if not token.alive()or not self.enabled then return end
                    visual(item);count=count+1
                    if count%80==0 then ctx:wait(.03)end
                end
                flushScheduled=false
                if next(pending)then added(next(pending))end
            end)
        end
        ctx:connect("performance:added", workspace.DescendantAdded, added)
        ctx:connect("performance:lighting", lighting.ChildAdded, visual)
        ctx:spawn("performance:initial", function(token)
            local candidates = workspace:QueryDescendants("BasePart, Decal, Texture, ParticleEmitter, Trail, Beam, Smoke, Fire, Sparkles, Sound")
            for i, object in ipairs(candidates) do
                if not token.alive() or not self.enabled then return end
                visual(object)
                if i % 160 == 0 then ctx:wait(0.03) end
            end
            for _, object in ipairs(lighting:GetChildren()) do visual(object) end
            ctx.performanceReady = true
        end)
    end
    ctx:addCleanup(function()
        self:apply(false)
        if self.oldFps and type(setfpscap) == "function" then pcall(setfpscap,self.oldFps) end
    end)
    self:apply(ctx.config.lowQuality ~= false)
    ctx.performance = self
    return self
end
return Performance
