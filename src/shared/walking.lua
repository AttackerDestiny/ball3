-- Walking combat observes ordinary collectible/FX events without hooking game code.
local Walking = {}
local ICONS = {['2319083910']='impale',['1442700745']='rage',['4528208186']='flame'}
function Walking.kind(icon)
    return type(icon)=='string' and ICONS[icon:match('%d+')] or nil
end
function Walking.new(ctx,fields,travel)
    local self={tokens={},flames={},ignored={},nextScan=0,nextMove=0,nextDig=0,pathAt=0,waypoints=nil,steps=0}
    local rs=ctx.services.ReplicatedStorage
    local events=rs:FindFirstChild('Events')
    local function token(part)
        if not part:IsA('BasePart') then return end
        local decal=part:FindFirstChild('FrontDecal')or part:FindFirstChildWhichIsA('Decal')
        local kind=Walking.kind(decal and decal.Texture)
        if decal and part.Transparency<0.95 and not self.tokens[part] then self.tokens[part]={kind=kind or 'ordinary',at=os.clock()} end
    end
    local folder=workspace:FindFirstChild('Collectibles')
    if folder then
        for _,part in ipairs(folder:GetChildren())do token(part)end
        ctx:connect('walking:tokens',folder.ChildAdded,function(part)
            -- The icon may arrive a frame later. The periodic bounded scan retries it.
            token(part)
        end)
        ctx:connect('walking:removed',folder.ChildRemoved,function(part)self.tokens[part]=nil;self.ignored[part]=nil end)
    end
    local fx=events and events:FindFirstChild('LocalFX')
    if fx then ctx:connect('walking:flames',fx.OnClientEvent,function(name,data)
        if name~='LocalFlames'or type(data)~='table'or data.A~='N'or data.PID~=ctx.player.UserId or typeof(data.P)~='Vector3' then return end
        if not self.flames[data.P]then
            local count=0
            for key,v in pairs(self.flames)do if v.expires<=os.clock()then self.flames[key]=nil else count=count+1 end end
            if count>=128 then return end
        end
        self.flames[data.P]={position=data.P,dark=data.D==true,expires=os.clock()+math.min(tonumber(data.T)or 8,12)}
    end)end
    function self:stop()
        self.zone=nil;self.waypoints=nil;self.goal=nil;ctx:cancel('walking:path')
        local m=self.character;local h=m and m:FindFirstChildOfClass('Humanoid');local r=m and m:FindFirstChild('HumanoidRootPart')
        if h then if self.walkSpeed~=nil then h.WalkSpeed=self.walkSpeed end;if self.rotate~=nil then h.AutoRotate=self.rotate end;if r then h:MoveTo(r.Position)end end
        self.rotate=nil;self.walkSpeed=nil;self.selected=nil;self.character=nil
    end
    function self:dig(model)
        if os.clock()<self.nextDig then return end
        self.nextDig=os.clock()+0.65
        local tool=model:FindFirstChildOfClass('Tool')
        if tool then pcall(tool.Activate,tool)
        else
            local remote=events and events:FindFirstChild('ToolCollect')
            if remote then pcall(remote.FireServer,remote)end
        end
    end
    local function dangerous(position,hazards)
        local n=0
        for part,at in pairs(hazards or {})do
            if part.Parent and os.clock()-at<5 then
                n=n+1
                local delta=Vector2.new(position.X-part.Position.X,position.Z-part.Position.Z)
                local radius=math.max(6,math.min(14,math.max(part.Size.X,part.Size.Z)/2+3))
                if delta.Magnitude<radius then return true end
                if n>=64 then break end
            end
        end
        return false
    end
    function self:step(target,hazards)
        local model=ctx.player.Character;local h=model and model:FindFirstChildOfClass('Humanoid');local root=model and model:FindFirstChild('HumanoidRootPart')
        if not h or h.Health<=0 or not root then self:stop();return false end
        local zone=fields.at(target)
        if not zone then ctx.combatDetail='Waiting for target field';return false end
        if self.character~=model then self:stop();self.character=model;self.rotate=h.AutoRotate;self.walkSpeed=h.WalkSpeed end
        h.WalkSpeed=math.clamp(tonumber(ctx.config.walkSpeed)or 45,16,90)
        if self.zone~=zone or not fields.contains(zone,root.Position) then
            self.zone=zone;self.waypoints=nil
            if not fields.contains(zone,root.Position) then
                ctx:setStatus('APPROACHING_FIELD',zone.Name)
                if not travel.to(ctx,fields.clamp(zone,target,10),12)then return false end
            end
        end
        if os.clock()>=self.nextScan then
            self.nextScan=os.clock()+0.25
            local container=workspace:FindFirstChild('Collectibles')
            if container then local scanned=0;for _,part in ipairs(container:GetChildren())do token(part);scanned=scanned+1;if scanned>=500 then break end end end
        end
        local face,nearest
        self.flameCount=0
        for key,flame in pairs(self.flames)do
            if flame.expires<=os.clock()then self.flames[key]=nil
            else
                self.flameCount=self.flameCount+1
                local d=(root.Position-flame.position).Magnitude
                if not flame.dark and d>3 and d<30 and fields.contains(zone,flame.position)and(not nearest or d<nearest)then face,nearest=flame.position,d end
            end
        end
        if face then
            h.AutoRotate=false
            local look=Vector3.new(face.X,root.Position.Y,face.Z)
            if (look-root.Position).Magnitude>0.2 then root.CFrame=CFrame.lookAt(root.Position,look)end
            ctx.combatDetail='Walking · facing flame and digging'
        else h.AutoRotate=true;ctx.combatDetail='Walking · combat tokens'end
        self:dig(model)
        if os.clock()<self.nextMove then return true end
        self.nextMove=os.clock()+0.15
        local goal,best,selected
        for part,data in pairs(self.tokens)do
            if not part.Parent or part.Transparency>=0.95 or os.clock()-data.at>25 then self.tokens[part]=nil;self.ignored[part]=nil
            elseif fields.contains(zone,part.Position,2)and math.abs(root.Position.Y-part.Position.Y)<10 and not dangerous(part.Position,hazards)
                and (not self.ignored[part]or self.ignored[part]<os.clock())then
                local d=(root.Position-part.Position).Magnitude
                local score=d-(data.kind=='impale'and 55 or data.kind=='rage'and 30 or data.kind=='flame'and 45 or 0)
                if part==self.selected then score=score-8 end
                if not best or score<best then goal,best,selected=part.Position,score,part end
            end
        end
        self.selected=selected
        if selected and (goal-root.Position).Magnitude<4 then self.ignored[selected]=os.clock()+2;self.collectedAttempts=(self.collectedAttempts or 0)+1 end
        if not goal then
            local angle=os.clock()*0.45
            goal=target+Vector3.new(math.cos(angle)*15,0,math.sin(angle)*15)
        end
        goal=fields.clamp(zone,goal,5)
        if dangerous(goal,hazards)or dangerous(root.Position,hazards)then
            local escape
            for i=0,7 do
                local p=fields.clamp(zone,root.Position+Vector3.new(math.cos(i*math.pi/4)*14,0,math.sin(i*math.pi/4)*14),4)
                if not dangerous(p,hazards)then escape=p;break end
            end
            if escape then goal=escape end
        end
        if self.lastPosition and (root.Position-self.lastPosition).Magnitude<1 and self.goal and (root.Position-self.goal).Magnitude>7 then self.stuck=(self.stuck or 0)+1 else self.stuck=0 end
        self.lastPosition=root.Position
        if self.stuck>=5 then
            h.Jump=true
            if selected then self.ignored[selected]=os.clock()+6 end
            if not ctx.tasks['walking:path']and os.clock()>=self.pathAt then
                self.pathAt=os.clock()+3
                local origin,destination=root.Position,goal
                ctx:spawn('walking:path',function(t)
                    local path=game:GetService('PathfindingService'):CreatePath({AgentRadius=2,AgentHeight=5,AgentCanJump=true})
                    local ok=pcall(path.ComputeAsync,path,origin,destination)
                    if ok and t.alive()and path.Status==Enum.PathStatus.Success then self.waypoints=path:GetWaypoints();self.waypoint=2;self.pathGoal=destination end
                    path:Destroy()
                end)
            end
            self.stuck=0
        end
        if self.waypoints and self.pathGoal and (self.pathGoal-goal).Magnitude>15 then self.waypoints=nil end
        if self.waypoints then
            local wp=self.waypoints[self.waypoint]
            if wp then
                if (root.Position-wp.Position).Magnitude<4 then self.waypoint=self.waypoint+1 end
                if wp.Action==Enum.PathWaypointAction.Jump then h.Jump=true end
                goal=fields.clamp(zone,wp.Position,2)
            else self.waypoints=nil end
        end
        self.goal=goal;h:MoveTo(goal);self.steps=self.steps+1
        return true
    end
    ctx:addCleanup(function()self:stop()end)
    return self
end
return Walking
