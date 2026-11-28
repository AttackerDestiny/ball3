local function fixture(options)
 options=options or {};local files,calls={},{};local env={}
 local sandbox=setmetatable({writefile=function(p,s)if options.writeError then error('denied')end;files[p]=s end,readfile=function(p)assert(files[p]);return files[p]end,identifyexecutor=function()return options.executor or 'Delta'end,queue_on_teleport=not options.noQueue and function(s)if options.queueError then error('queue failed')end;calls[#calls+1]=s end or nil},{__index=_G})
 local module=assert(loadfile('src/shared/continuation.lua','t',sandbox))()
 return {install=function(source,job)return module.install(env,source,job)end,files=files,calls=calls,env=env,sandbox=sandbox,handler=module.arceusHandler}
end
local n=0;local function test(name,fn)fn();n=n+1;print('ok '..n..' - '..name)end
test('loader is cached and queued before room selection',function()
 local f=fixture();local s=f.install('return 42','a');assert(s.ready and s.queued and #f.calls==1);assert(f.files['vichop.lua']==f.files['vichop.lua.tmp']);assert(f.files['vichop.lua']:find('return 42',1,true))
end)
test('same-server updates rewrite cache but do not accumulate queued starts',function()
 local f=fixture();f.install('return 42','a');f.install('return 43','a');assert(#f.calls==1);assert(f.files['vichop.lua']:find('return 43',1,true));f.install('return 43','b');assert(#f.calls==2)
end)
test('queued loader recovers staged source if primary is absent',function()
 local f=fixture();f.install('return 42','a');f.files['vichop.lua']=nil
 local ran=false;local sandbox={pcall=pcall,type=type,assert=assert,readfile=f.sandbox.readfile,loadstring=function(s)assert(s==f.files['vichop.lua.tmp']);return function()ran=true end end}
 assert(load(f.calls[1],'queued','t',sandbox))();assert(ran)
end)
test('Opiumware preserves autoexecute and never queues',function()
 local f=fixture({executor='OpiumwareMac'});local r=f.install('return 42','a');assert(r.ready and r.mode=='autoexec'and #f.calls==0)
end)
test('unavailable continuation fails explicitly and permits a later retry',function()
 for _,o in ipairs({{writeError=true},{noQueue=true},{queueError=true}})do local f=fixture(o);assert(not f.install('return 42','a').ready);assert(not f.env.__VICHOP_CONTINUATION)end
 local f=fixture();assert(not f.install('','a').ready)
end)
test('Arceus installs an exact autoexecute handler and avoids native queue',function()
 local f=fixture({executor='Arceus X'});local state=f.install('return 42','a')
 assert(state.ready and state.mode=='autoexec'and not state.queued and #f.calls==0)
 assert(f.files['../Autoexec/vichop.lua']==f.handler)
end)
print('Passed '..n..' continuation checks')
