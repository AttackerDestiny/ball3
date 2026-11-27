-- One bounded approach owner; restore character physics on success, stop or error.
local Travel = {}
function Travel.to(ctx, destination, timeout)
    if ctx.travelBusy then return false end
    ctx.travelBusy = true
    local record
    local function restore()
        if not record or record.restored then return end
        record.restored = true
        if record.tween then pcall(record.tween.Cancel,record.tween);pcall(record.tween.Destroy,record.tween) end
        for part,value in pairs(record.collisions)do if part.Parent then part.CanCollide=value end end
        if record.root.Parent then record.root.Anchored=record.anchored end
        if record.humanoid.Parent then record.humanoid.AutoRotate=record.rotate end
    end
    if not ctx._travelCleanup then
        ctx._travelCleanup=true;ctx:addCleanup(function() if ctx._travelRestore then ctx._travelRestore() end end)
    end
    ctx._travelRestore=restore
    local ok,result=pcall(function()
        local model=ctx.player.Character
        local h=model and model:FindFirstChildOfClass("Humanoid")
        local root=model and model:FindFirstChild("HumanoidRootPart")
        if not root or not h or h.Health<=0 then return false end
        if (root.Position-destination).Magnitude<6 then return true end
        record={root=root,humanoid=h,anchored=root.Anchored,rotate=h.AutoRotate,collisions={}}
        for _,part in ipairs(model:QueryDescendants("BasePart"))do record.collisions[part]=part.CanCollide;part.CanCollide=false end
        h.AutoRotate=false;root.Anchored=true
        local duration=math.clamp((root.Position-destination).Magnitude/85,0.1,timeout or 12)
        record.tween=ctx.services.TweenService:Create(root,TweenInfo.new(duration,Enum.EasingStyle.Linear),{CFrame=CFrame.new(destination)})
        record.tween:Play()
        local deadline=os.clock()+duration+0.5
        while ctx:alive() and ctx.player.Character==model and h.Health>0 and os.clock()<deadline do
            if (root.Position-destination).Magnitude<4 then return true end
            ctx:wait(0.05)
        end
        return false
    end)
    restore();ctx._travelRestore=nil;ctx.travelBusy=false
    return ok and result==true
end
return Travel
