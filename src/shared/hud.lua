-- A static native HUD. Call update from a role controller; it owns no polling loop.
local Hud = {}

local COLORS = {
    background = Color3.fromRGB(13, 19, 27),
    panel = Color3.fromRGB(21, 29, 39),
    border = Color3.fromRGB(45, 60, 74),
    text = Color3.fromRGB(237, 244, 247),
    muted = Color3.fromRGB(139, 159, 174),
    green = Color3.fromRGB(100, 231, 176),
    amber = Color3.fromRGB(255, 202, 109),
    red = Color3.fromRGB(255, 130, 139),
}

local function instance(className, properties, parent)
    local object = Instance.new(className)
    for key, value in pairs(properties) do
        object[key] = value
    end
    object.Parent = parent
    return object
end

local function corner(parent, radius)
    instance("UICorner", { CornerRadius = UDim.new(0, radius) }, parent)
end

local function label(parent, text, x, y, width, height, size, color, font)
    return instance("TextLabel", {
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Position = UDim2.fromOffset(x, y),
        Size = UDim2.fromOffset(width, height),
        Font = font or Enum.Font.Gotham,
        Text = text,
        TextColor3 = color or COLORS.text,
        TextSize = size,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, parent)
end

local function number(value)
    local numeric = tonumber(value)
    if not numeric or numeric ~= numeric or math.abs(numeric) == math.huge then
        return "—"
    end
    local integer = tostring(math.max(0, math.floor(numeric + 0.5)))
    local formatted = integer:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return formatted:sub(1, 1) == "," and formatted:sub(2) or formatted
end

local function duration(value)
    local seconds = math.max(0, math.floor(tonumber(value) or 0))
    return string.format("%02d:%02d:%02d", math.floor(seconds / 3600), math.floor(seconds / 60) % 60, seconds % 60)
end

local function stateColor(state)
    local lower = string.lower(tostring(state))
    if lower:find("error", 1, true) or lower:find("fail", 1, true) or lower:find("lost", 1, true) then
        return COLORS.red
    end
    if lower:find("spawn", 1, true) or lower:find("fight", 1, true) or lower:find("hunt", 1, true)
        or lower:find("confirm", 1, true) or lower:find("reward", 1, true) then
        return COLORS.green
    end
    return COLORS.amber
end

function Hud.new(ctx, initialStats)
    local self = {
        ctx = ctx,
        stats = initialStats or {},
        state = "STARTING",
        detail = "Connecting to fleet",
        labels = {},
        lastDraw = -math.huge,
        startedAt = os.time(),
        destroyed = false,
        connections = {},
    }
    setmetatable(self, { __index = Hud })

    local playerGui = ctx.player:FindFirstChildOfClass("PlayerGui")
    local parent = playerGui or ctx.services.CoreGui
    local name = "VichopV2_" .. tostring(ctx.role)
    local previous = parent:FindFirstChild(name)
    if previous then
        previous:Destroy()
    end
    self.screen = instance("ScreenGui", {
        Name = name,
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        DisplayOrder = 1000,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, parent)

    local killer = ctx.role == "killer"
    local width, height = killer and 344 or 256, killer and 302 or 100
    self.window = instance("Frame", {
        Name = "Window",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, killer and 0.54 or 0.25),
        Size = UDim2.fromOffset(width, height),
        BackgroundColor3 = COLORS.background,
        BackgroundTransparency = 0.04,
        BorderSizePixel = 0,
        Active = true,
    }, self.screen)
    corner(self.window, 12)
    self.stroke = instance("UIStroke", {
        Color = COLORS.border,
        Transparency = 0.15,
        Thickness = 1,
    }, self.window)

    local header = instance("Frame", {
        Name = "DragHeader",
        Size = UDim2.new(1, 0, 0, 46),
        BackgroundTransparency = 1,
        Active = true,
    }, self.window)
    label(header, "VICHOP", 16, 9, 130, 22, 17, COLORS.text, Enum.Font.GothamBold)
    local role = label(header, string.upper(ctx.role), width - 101, 12, 85, 17, 10, COLORS.muted, Enum.Font.GothamMedium)
    role.TextXAlignment = Enum.TextXAlignment.Right
    self.dot = instance("Frame", {
        Position = UDim2.fromOffset(17, 52),
        Size = UDim2.fromOffset(7, 7),
        BackgroundColor3 = COLORS.amber,
        BorderSizePixel = 0,
    }, self.window)
    corner(self.dot, 4)
    self.labels.state = label(self.window, "Starting", 33, 45, width - 49, 22, 13, COLORS.amber, Enum.Font.GothamMedium)
    self.labels.detail = label(self.window, self.detail, 16, 71, width - 32, 18, 10, COLORS.muted)

    if killer then
        local function card(x, y, title, key)
            local box = instance("Frame", {
                Position = UDim2.fromOffset(x, y),
                Size = UDim2.fromOffset(150, 54),
                BackgroundColor3 = COLORS.panel,
                BorderSizePixel = 0,
            }, self.window)
            corner(box, 7)
            label(box, title, 10, 5, 130, 15, 9, COLORS.muted, Enum.Font.GothamMedium)
            self.labels[key] = label(box, "0", 10, 22, 130, 26, 21, COLORS.text, Enum.Font.GothamBold)
        end
        card(16, 100, "SESSION KILLS", "sessionKills")
        card(178, 100, "SESSION STINGERS", "sessionStingers")
        card(16, 162, "TOTAL KILLS", "totalKills")
        card(178, 162, "TOTAL STINGERS", "totalStingers")
        self.labels.rate = label(self.window, "— stingers / hour", 16, 227, 192, 17, 10, COLORS.green, Enum.Font.GothamMedium)
        self.labels.fleet = label(self.window, "Fleet —", 224, 227, 104, 17, 10, COLORS.muted)
        self.labels.fleet.TextXAlignment = Enum.TextXAlignment.Right
        self.labels.result = label(self.window, "Last result: None", 16, 252, width - 32, 17, 10, COLORS.muted)
        self.labels.uptime = label(self.window, "UPTIME  00:00:00", 16, 277, width - 32, 14, 9, COLORS.muted, Enum.Font.GothamMedium)
    end

    local inputService = game:GetService("UserInputService")
    local dragging, startInput, startPosition = false, nil, nil
    local prefix = "hud:" .. tostring(ctx.role) .. ":"
    local function connect(suffix, signal, callback)
        local key = prefix .. suffix
        ctx:connect(key, signal, callback)
        self.connections[#self.connections + 1] = key
    end
    connect("begin", header.InputBegan, function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging, startInput, startPosition = true, input.Position, self.window.Position
        end
    end)
    connect("move", inputService.InputChanged, function(input)
        if self.destroyed or not dragging then
            return
        end
        if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
            local offset = input.Position - startInput
            self.window.Position = UDim2.new(startPosition.X.Scale, startPosition.X.Offset + offset.X, startPosition.Y.Scale, startPosition.Y.Offset + offset.Y)
        end
    end)
    connect("end", inputService.InputEnded, function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
    if type(ctx.addCleanup) == "function" then
        ctx:addCleanup(function()
            self:destroy()
        end)
    end
    self:update(self.state, self.detail, self.stats)
    return self
end

function Hud:update(state, detail, stats)
    if self.destroyed then
        return
    end
    self.state = state or self.state
    self.detail = detail or self.detail
    self.stats = stats or self.stats
    if os.clock() - self.lastDraw < 1 then
        return
    end
    self.lastDraw = os.clock()
    local function text(key, value)
        local target = self.labels[key]
        if target and target.Text ~= value then
            target.Text = value
        end
    end
    text("state", tostring(self.state):gsub("_", " "))
    text("detail", tostring(self.detail))
    local color = stateColor(self.state)
    if self.dot.BackgroundColor3 ~= color then
        self.dot.BackgroundColor3 = color
        self.labels.state.TextColor3 = color
    end
    local values = self.stats
    if self.ctx.role == "killer" then
        for _, key in ipairs({ "sessionKills", "sessionStingers", "totalKills", "totalStingers" }) do
            text(key, number(values[key]))
        end
        local startedAt = tonumber(values.sessionStartedAt or values.sessionStart or values.startedAt) or self.startedAt
        local uptime = math.max(0, os.time() - startedAt)
        local rate = uptime > 0 and (tonumber(values.sessionStingers) or 0) * 3600 / uptime or 0
        text("rate", number(rate) .. " stingers / hour")
        text("fleet", "Fleet " .. number(values.activeSearchers or values.activeSearcherCount))
        text("result", "Last result: " .. tostring(values.lastResult or self.ctx.lastResult or "None"))
        text("uptime", "UPTIME  " .. duration(uptime))
    end
end

function Hud:destroy()
    if self.destroyed then
        return
    end
    self.destroyed = true
    for _, key in ipairs(self.connections) do
        self.ctx:disconnect(key)
    end
    if self.screen then
        self.screen:Destroy()
    end
end

return Hud
