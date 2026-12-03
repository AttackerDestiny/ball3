-- Compact AFK dock. The complete control surface is supplied by WindUI on demand.
local Hud={}
Hud.version='2.1.1'
local C={base=Color3.fromRGB(12,20,26),edge=Color3.fromRGB(45,71,77),text=Color3.fromRGB(235,245,244),muted=Color3.fromRGB(138,161,165),mint=Color3.fromRGB(102,232,194)}
local function make(class,props,parent)
    local object=Instance.new(class);for k,v in pairs(props)do object[k]=v end;object.Parent=parent;return object
end
function Hud.new(ctx,stats)
    local app=ctx.env and ctx.env.__VICHOP_APPLICATION
    if ctx.role~='app' and app and app.hud then
        app.hud.ctx=ctx
        return setmetatable({window=app.hud.window,screen=app.hud.screen,stats=stats or {}},{__index={
            update=function(_,state,detail,values)app.hud:update(state,detail,values)end,
            destroy=function()end,
        }})
    end
    local self=setmetatable({ctx=ctx,stats=stats or {},state='STARTING',detail='Connecting',lastDraw=-math.huge,startedAt=os.time(),destroyed=false},{__index=Hud})
    local parent=ctx.player:FindFirstChildOfClass('PlayerGui')or ctx.services.CoreGui
    local name='VichopV2_'..ctx.role;local old=parent:FindFirstChild(name);if old then old:Destroy()end
    self.screen=make('ScreenGui',{Name=name,ResetOnSpawn=false,IgnoreGuiInset=false,DisplayOrder=1000,ZIndexBehavior=Enum.ZIndexBehavior.Sibling},parent)
    self.window=make('TextButton',{Name='OpenVichop',Text='',Size=UDim2.fromOffset(280,92),Position=UDim2.new(1,-16,1,-22),AnchorPoint=Vector2.new(1,1),BackgroundColor3=C.base,BackgroundTransparency=.03,AutoButtonColor=false},self.screen)
    make('UICorner',{CornerRadius=UDim.new(0,14)},self.window)
    make('UIStroke',{Color=C.edge,Transparency=.15,Thickness=1},self.window)
    local function label(name,text,x,y,w,size,color)
        return make('TextLabel',{Name=name,Text=text,BackgroundTransparency=1,Position=UDim2.fromOffset(x,y),Size=UDim2.fromOffset(w,22),TextColor3=color,Font=Enum.Font.GothamMedium,TextSize=size,TextXAlignment=Enum.TextXAlignment.Left,TextTruncate=Enum.TextTruncate.AtEnd},self.window)
    end
    label('Brand','VICHOP',16,10,90,14,C.text)
    label('Role',string.upper(ctx.role)..'  /  OPEN  →',114,10,152,10,C.muted)
    self.status=label('Status','Starting',26,37,236,12,C.mint)
    self.dot=make('Frame',{Size=UDim2.fromOffset(5,5),Position=UDim2.fromOffset(16,46),BackgroundColor3=C.mint},self.window);make('UICorner',{CornerRadius=UDim.new(1,0)},self.dot)
    self.summary=label('Summary','Fleet connecting',16,62,248,11,C.muted)
    local last=-math.huge
    local function open()
        if os.clock()-last<.2 then return end;last=os.clock()
        if ctx.options then ctx.options:open()end
    end
    ctx:connect('hud:open',self.window.Activated,open)
    ctx:connect('hud:mouse',self.window.MouseButton1Click,open)
    ctx:addCleanup(function()self:destroy()end)
    self:update(self.state,self.detail,self.stats)
    return self
end
function Hud:update(state,detail,stats)
    if self.destroyed then return end
    self.state,self.detail,self.stats=state or self.state,detail or self.detail,stats or self.stats
    if os.clock()-self.lastDraw<1 then return end;self.lastDraw=os.clock()
    self.status.Text=self.state:gsub('_',' ')
    if self.ctx.role=='killer'then
        self.summary.Text=tostring(self.stats.totalKills or 0)..' kills    ·    '..tostring(self.stats.totalStingers or 0)..' stingers'
    else self.summary.Text='SEARCH FLEET   ·   '..tostring(self.ctx.activeSearchers or '—')..' online'end
    if self.ctx.options then self.ctx.options:refresh()end
end
function Hud:destroy()
    if self.destroyed then return end;self.destroyed=true
    self.ctx:disconnect('hud:open');self.ctx:disconnect('hud:mouse')
    if self.screen then self.screen:Destroy()end
end
return Hud
