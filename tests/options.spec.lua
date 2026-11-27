local Nectar=assert(loadfile('src/shared/nectar.lua'))()
local clock=0;local ctx={config={killMode='fly',nectarSaving={enabled=false,nectar='Comforting',planter='Paper',field='Dandelion Field',harvest='either'}},events={},saves=0}
function ctx:connect(key,signal,callback)self.events[key]=callback end
function ctx:saveConfig()self.saves=self.saves+1 end
local env=setmetatable({
 Instance={new=function()return {}end},Color3={fromRGB=function()return {}end},UDim2={fromOffset=function()return {}end,fromScale=function()return {}end,new=function()return {}end},UDim={new=function()return {}end},Vector2={new=function()return {}end},Enum={Font={Gotham='Gotham',GothamBold='Bold'}},os={clock=function()return clock end}
},{__index=_G})
local mod=assert(loadfile('src/shared/options.lua','t',env))()
local perf={apply=function(self,value)self.value=value end}
local ui=mod.new(ctx,{screen={}},Nectar,perf)
ctx.events['options:type']();assert(ctx.config.nectarSaving.nectar=='Invigorating'and ctx.config.nectarSaving.field=='Clover Field')
ctx.events['options:field']();assert(ctx.config.nectarSaving.field=='Cactus Field')
ctx.events['options:harvest']();assert(ctx.config.nectarSaving.harvest=='time')
print('ok 1 - selecting a nectar chooses a compatible field and persists harvest preferences')
local before=ctx.saves
ctx.events['options:mode']();assert(ctx.config.killMode=='walk');ctx.events['options:mouse:mode']();assert(ctx.config.killMode=='walk'and ctx.saves==before+1)
clock=.3;ctx.events['options:mouse:mode']();assert(ctx.config.killMode=='fly'and ctx.saves==before+2)
print('ok 2 - desktop and touch activation share a debounce and save exactly once')
ctx.events['options:quality']();assert(ctx.config.lowQuality==false and perf.value==false)
ctx.events['options:pause']();assert(ctx.config.pauseHopping)
print('ok 3 - quality and fleet controls apply settings without starting a second controller')
print('Passed 3 settings tests')
