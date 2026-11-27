-- Run with: lua tests/movement.spec.lua
-- Isolate the controller's actual movement functions without starting a hunt.
local file = assert(io.open("src/killer.lua", "r"))
local source = file:read("*a"); file:close()
local movementSource = assert(source:match("(local movement\n.-)\nlocal function ownedHive"), "movement section missing")

local function signal()
    local listeners = {}
    return {
        Connect = function(_, fn)
            local connection = {active = true, fn = fn}
            function connection:Disconnect() self.active = false end
            table.insert(listeners, connection)
            return connection
        end,
        Fire = function(_, ...)
            for _, listener in ipairs(listeners) do if listener.active then listener.fn(...) end end
        end,
    }
end

local function fixture()
    local function part(name, canCollide)
        return {Name = name, Parent = true, CanCollide = canCollide,
            IsA = function(_, class) return class == "BasePart" end}
    end
    local function character()
        local root, torso, decoration = part("HumanoidRootPart", false), part("UpperTorso", true), part("Decoration", false)
        root.Position, root.CFrame = {}, {Rotation = {}}
        local model = {DescendantAdded = signal(), parts = {root, torso, decoration}}
        function model:QueryDescendants(selector) assert(selector == "BasePart"); return self.parts end
        local humanoid = {AutoRotate = true, Parent = true}
        return {model = model, humanoid = humanoid, root = root, torso = torso, decoration = decoration}
    end
    local current = character()
    local ctx = {connections = {}, cleanup = {}}
    function ctx:addCleanup(fn) table.insert(self.cleanup, fn) end
    function ctx:disconnect(name)
        if self.connections[name] then self.connections[name]:Disconnect(); self.connections[name] = nil end
    end
    function ctx:connect(name, event, fn)
        self:disconnect(name)
        self.connections[name] = event:Connect(fn)
    end
    local simulation = signal()
    local environment = setmetatable({
        ctx = ctx, S = {RunService = {PreSimulation = simulation}}, hud = {destroy = function() end},
        character = function() return current.model, current.humanoid, current.root end,
        Instance = {new = function(class)
            local object = {ClassName = class, destroys = 0}
            function object:Destroy() self.destroys = self.destroys + 1; self.Parent = nil end
            return object
        end},
        Enum = {PositionAlignmentMode = {OneAttachment = "OneAttachment"}, OrientationAlignmentMode = {OneAttachment = "OneAttachment"}},
    }, {__index = _G})
    local start, stop = assert(load(movementSource .. "\nreturn startMovement, stopMovement", "killer-movement", "t", environment))()
    return {ctx = ctx, current = current, start = start, stop = stop, simulation = simulation, part = part,
        replace = function() current = character(); return current end}
end

local total = 0
local function test(name, fn) fn(); total = total + 1; print("ok " .. total .. " - " .. name) end

test("physics step disables torso collisions again after Humanoid reenables them", function()
    local f = fixture()
    local move = assert(f.start())
    assert(not f.current.torso.CanCollide and not f.current.humanoid.AutoRotate)
    f.current.torso.CanCollide = true
    f.simulation:Fire()
    assert(not f.current.torso.CanCollide)
    local lower = f.part("LowerTorso", true)
    f.current.model.DescendantAdded:Fire(lower)
    assert(not lower.CanCollide)
    lower.CanCollide, f.current.torso.CanCollide = true, true
    f.simulation:Fire()
    assert(not lower.CanCollide and not f.current.torso.CanCollide)
    assert(f.start() == move, "healthy movement must not add competing constraints")
end)

test("movement cleanup restores original collisions and disconnects the physics writer", function()
    local f = fixture()
    local move = assert(f.start())
    local lower = f.part("LowerTorso", true)
    f.current.model.DescendantAdded:Fire(lower)
    f.stop()
    assert(f.current.torso.CanCollide and lower.CanCollide)
    assert(not f.current.root.CanCollide and not f.current.decoration.CanCollide)
    assert(f.current.humanoid.AutoRotate and not f.ctx.connections["combat:noclip"])
    assert(not f.ctx.connections["combat:characterPart"])
    f.simulation:Fire()
    assert(f.current.torso.CanCollide and lower.CanCollide, "stopped frame callback changed restored physics")
    f.stop()
    for _, object in ipairs(move.objects) do assert(object.destroys == 1) end
end)

test("respawn restores the old character and binds collision enforcement to the replacement", function()
    local f = fixture()
    local old, move = f.current, assert(f.start())
    local nextCharacter = f.replace()
    local replacement = assert(f.start())
    assert(replacement ~= move and old.torso.CanCollide and old.humanoid.AutoRotate)
    nextCharacter.torso.CanCollide = true
    f.simulation:Fire()
    assert(not nextCharacter.torso.CanCollide and old.torso.CanCollide)
    for _, cleanup in ipairs(f.ctx.cleanup) do cleanup() end
    assert(nextCharacter.torso.CanCollide and nextCharacter.humanoid.AutoRotate)
end)

print("Passed " .. total .. " combat movement tests")
