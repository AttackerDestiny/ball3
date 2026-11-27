-- Field geometry is shared by walking combat and explicit nectar maintenance.
local Fields = {}
function Fields.contains(zone, position, margin)
    if not zone or not position then return false end
    local p = zone.CFrame:PointToObjectSpace(position)
    local inset = margin or 0
    return math.abs(p.X) <= math.max(0, zone.Size.X / 2 - inset)
        and math.abs(p.Z) <= math.max(0, zone.Size.Z / 2 - inset)
        and math.abs(p.Y) < 35
end
function Fields.at(position)
    local folder = workspace:FindFirstChild("FlowerZones")
    if not folder then return nil end
    local best, distance
    for _, zone in ipairs(folder:GetChildren()) do
        if zone:IsA("BasePart") and Fields.contains(zone, position) then
            local d = math.abs(zone.Position.Y - position.Y)
            if not distance or d < distance then best, distance = zone, d end
        end
    end
    return best
end
function Fields.clamp(zone, position, margin)
    local p = zone.CFrame:PointToObjectSpace(position)
    local x, z = math.max(0, zone.Size.X / 2 - (margin or 4)), math.max(0, zone.Size.Z / 2 - (margin or 4))
    return zone.CFrame:PointToWorldSpace(Vector3.new(math.clamp(p.X, -x, x), zone.Size.Y / 2 + 2, math.clamp(p.Z, -z, z)))
end
return Fields
