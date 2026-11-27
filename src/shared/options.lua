local Options = {}
function Options.new(ctx,hud,nectar,performance)
    local function new(class,props,parent)
        local o=Instance.new(class);for k,v in pairs(props)do o[k]=v end;o.Parent=parent;return o
    end
    local function button(text,y,parent)
        return new('TextButton',{Text=text,Position=UDim2.fromOffset(12,y),Size=UDim2.new(1,-24,0,29),BackgroundColor3=Color3.fromRGB(27,40,52),TextColor3=Color3.fromRGB(235,244,248),Font=Enum.Font.Gotham,TextSize=11,BorderSizePixel=0},parent)
    end
    local panel=new('Frame',{Name='Settings',AnchorPoint=Vector2.new(.5,.5),Position=UDim2.fromScale(.5,.5),Size=UDim2.fromOffset(320,418),BackgroundColor3=Color3.fromRGB(13,19,27),Visible=false,ZIndex=20},hud.screen)
    new('UICorner',{CornerRadius=UDim.new(0,10)},panel)
    local title=new('TextLabel',{Text='VICHOP · SETTINGS',BackgroundTransparency=1,TextColor3=Color3.fromRGB(235,244,248),Font=Enum.Font.GothamBold,TextSize=14,Position=UDim2.fromOffset(12,8),Size=UDim2.new(1,-24,0,26)},panel)
    local open=new('TextButton',{Name='SettingsButton',Text='SETTINGS',AnchorPoint=Vector2.new(1,0),Position=UDim2.new(1,-12,0,8),Size=UDim2.fromOffset(90,27),BackgroundColor3=Color3.fromRGB(27,40,52),TextColor3=Color3.fromRGB(235,244,248),Font=Enum.Font.Gotham,TextSize=10},hud.screen)
    local rows={}
    local function bind(name, object, callback)
        local lastClick=-math.huge
        local function activate()
            if os.clock()-lastClick<0.2 then return end
            lastClick=os.clock();callback()
        end
        ctx:connect('options:'..name,object.Activated,activate)
        ctx:connect('options:mouse:'..name,object.MouseButton1Click,activate)
    end
    local function save()ctx:saveConfig()end
    local function cycle(values,value)
        local at=1;for i,v in ipairs(values)do if v==value then at=i%#values+1;break end end;return values[at]
    end
    local function redraw()
        local c=ctx.config.nectarSaving
        rows.mode.Text='Combat: '..(ctx.config.killMode=='walk'and 'Walk in field'or 'Fly above')
        rows.nectar.Text='Nectar saving: '..(c.enabled and 'ON'or 'OFF')
        rows.type.Text='Nectar: '..c.nectar
        rows.planter.Text='Planter: '..c.planter
        rows.field.Text='Field: '..c.field
        rows.harvest.Text='Harvest: '..(({either='2 hours OR 100%',time='Every 2 hours',full='At 100%'})[c.harvest]or '2 hours OR 100%')
        rows.quality.Text='AFK low quality: '..(ctx.config.lowQuality~=false and 'ON'or 'OFF')
        rows.pause.Text='Fleet: '..(ctx.config.pauseHopping and 'PAUSED'or 'RUNNING')
        rows.status.Text=ctx.nectar and ctx.nectar.status or 'Ready'
    end
    local function row(name,y,callback)
        rows[name]=button('',y,panel);rows[name].Name=name;bind(name,rows[name],function()callback();save();redraw()end)
    end
    row('mode',42,function()ctx.config.killMode=ctx.config.killMode=='walk'and 'fly'or 'walk'end)
    row('nectar',76,function()local c=ctx.config.nectarSaving;c.enabled=not c.enabled;if ctx.nectar then ctx.nectar.nextCheck=0 end end)
    row('type',110,function()local c=ctx.config.nectarSaving;c.nectar=cycle(nectar.names,c.nectar);c.field=nectar.fields[c.nectar][1]end)
    row('planter',144,function()local c=ctx.config.nectarSaving;c.planter=cycle(nectar.planters,c.planter)end)
    row('field',178,function()local c=ctx.config.nectarSaving;c.field=cycle(nectar.fields[c.nectar],c.field)end)
    row('harvest',212,function()local c=ctx.config.nectarSaving;c.harvest=cycle({'either','time','full'},c.harvest)end)
    row('quality',246,function()ctx.config.lowQuality=not(ctx.config.lowQuality~=false);performance:apply(ctx.config.lowQuality)end)
    row('pause',280,function()ctx.config.pauseHopping=not ctx.config.pauseHopping end)
    rows.status=new('TextLabel',{Text='',BackgroundTransparency=1,TextColor3=Color3.fromRGB(145,175,185),Font=Enum.Font.Gotham,TextSize=10,Position=UDim2.fromOffset(12,316),Size=UDim2.new(1,-24,0,24),TextWrapped=true},panel)
    new('TextLabel',{Text='Dark flame conversion requires Dark Scythe.',BackgroundTransparency=1,TextColor3=Color3.fromRGB(145,175,185),Font=Enum.Font.Gotham,TextSize=10,Position=UDim2.fromOffset(12,346),Size=UDim2.new(1,-24,0,22)},panel)
    local close=button('Save & close',379,panel)
    bind('close',close,function()panel.Visible=false end)
    bind('open',open,function()redraw();panel.Visible=not panel.Visible end)
    redraw();ctx.options={panel=panel,rows=rows,refresh=redraw}
    return ctx.options
end
return Options
