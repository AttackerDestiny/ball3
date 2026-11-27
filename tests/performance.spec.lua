-- The visual preset must preserve gameplay objects and restore changed settings.
local function fixture()
 local function object(class,name,parent,props)
  local o=props or {};o.ClassName=class;o.Name=name;o.Parent=parent
  function o:IsA(c)return c==class or c=='BasePart'and class=='Part'end
  return o
 end
 local world={};local collectibles={Name='Collectibles',Parent=world};local bees={Name='Bees',Parent=world};local deco={Name='Decorations',Parent=world}
 local root=object('Part','Root',bees,{CastShadow=true,Material='Wood',Reflectance=.2,LocalTransparencyModifier=0})
 local icon=object('Decal','FrontDecal',collectibles,{Transparency=0})
 local texture=object('Texture','Wall',deco,{Transparency=0})
 local emitter=object('ParticleEmitter','Sparkles',bees,{Enabled=true})
 local terrain={WaterWaveSize=1,WaterWaveSpeed=1,WaterReflectance=1}
 world.QueryDescendants=function()return {root,icon,texture,emitter}end;world.FindFirstChildOfClass=function()return terrain end
 local lighting={GlobalShadows=true,FogEnd=100,GetChildren=function()return {}end}
 local render={QualityLevel='High'};local user={SavedQualityLevel='High'};local fps=60
 local ctx={config={},callbacks={},cleanups={}}
 function ctx:addCleanup(fn)self.cleanups[#self.cleanups+1]=fn end
 function ctx:cancel()end
 function ctx:disconnect(n)self.callbacks[n]=nil end
 function ctx:connect(n,_,fn)self.callbacks[n]=fn end
 function ctx:spawn(_,fn)fn({alive=function()return true end})end
 function ctx:wait()return true end
 local math2=setmetatable({clamp=function(n,a,b)return math.min(b,math.max(a,n))end},{__index=math})
 local env=setmetatable({workspace=world,game={GetService=function()return lighting end},Enum={Material={Plastic='Plastic'},QualityLevel={Level01='Low'},SavedQualitySetting={QualityLevel1='Low'}},math=math2,settings=function()return {Rendering=render}end,UserSettings=function()return {GetService=function()return user end}end,getfpscap=function()return fps end,setfpscap=function(n)fps=n end},{__index=_G})
 local module=assert(loadfile('src/shared/performance.lua','t',env))()
 return {ctx=ctx,make=function()return module.new(ctx)end,root=root,icon=icon,texture=texture,emitter=emitter,lighting=lighting,render=render,fps=function()return fps end,object=object,bees=bees}
end
local n=0
local function test(name,fn)fn();n=n+1;print('ok '..n..' - '..name)end
test('AFK preset hides bee visuals and decorative textures without hiding token icons',function()
 local f=fixture();f.make();assert(f.root.LocalTransparencyModifier==1 and f.root.CastShadow==false);assert(f.texture.Transparency==1 and f.icon.Transparency==0);assert(not f.emitter.Enabled);assert(f.fps()==30);assert(f.root.Parent==f.bees)
end)
test('disabling restores quality and original visual properties including repeated enables',function()
 local f=fixture();local p=f.make();p:apply(true);p:apply(false)
 assert(f.root.LocalTransparencyModifier==0 and f.root.CastShadow and f.root.Material=='Wood');assert(f.texture.Transparency==0 and f.emitter.Enabled);assert(f.render.QualityLevel=='High'and f.lighting.GlobalShadows);assert(f.fps()==60)
end)
test('new visual objects use the same event-based preset and cleanup removes writers',function()
 local f=fixture();f.make();local bee=f.object('Part','NewBee',f.bees,{CastShadow=true,Material='Wood',Reflectance=0,LocalTransparencyModifier=0})
 f.ctx.callbacks['performance:added'](bee);assert(bee.LocalTransparencyModifier==1)
 for _,fn in ipairs(f.ctx.cleanups)do fn()end
 assert(bee.LocalTransparencyModifier==0 and not f.ctx.callbacks['performance:added'])
end)
print('Passed '..n..' performance tests')
