-- Cache the unified entry point immediately, including before room selection.
-- Queue once per client context; role retries reuse this continuation.
local Continuation={}
function Continuation.install(env,source,jobId)
    if type(source)~='string'or source==''then return {ready=false,error='source_missing'}end
    if type(writefile)~='function'or type(readfile)~='function'then return {ready=false,error='file_access_unavailable'}end
    local cache='local s='..string.format('%q',source)..';getgenv().__VICHOP_UNIFIED_SOURCE=s;assert(loadstring(s))()'
    for _,path in ipairs({'vichop.lua.tmp','vichop.lua'})do
        local ok=pcall(writefile,path,cache)
        if not ok then return {ready=false,error='cache_write_failed'}end
    end
    local verified,saved=pcall(readfile,'vichop.lua')
    if not verified or saved~=cache then return {ready=false,error='cache_verification_failed'}end
    local identify=identifyexecutor or getexecutorname
    local ok,name=pcall(identify or function()return ''end)
    local opium=ok and type(name)=='string'and name:lower():find('opiumware',1,true)~=nil
    if opium then return {ready=true,mode='autoexec',queued=false}end
    local queue=queue_on_teleport or queueonteleport or(syn and syn.queue_on_teleport)or(fluxus and fluxus.queue_on_teleport)
    if type(queue)~='function'then return {ready=false,error='teleport_queue_unavailable'}end
    local previous=env.__VICHOP_CONTINUATION
    if previous and previous.jobId==jobId and previous.queued then return previous end
    local queued=pcall(queue,[=[local ok,source=pcall(readfile,'vichop.lua')
if not ok or type(source)~='string'or source==''then ok,source=pcall(readfile,'vichop.lua.tmp')end
assert(ok and type(source)=='string'and source~='','[Vichop] Cached loader unavailable; execute the loader again')
local run,err=loadstring(source)
assert(run,err)
run()]=])
    local state={ready=queued,queued=queued,jobId=jobId,mode='queue',error=not queued and 'teleport_queue_failed'or nil}
    if queued then env.__VICHOP_CONTINUATION=state end
    return state
end
return Continuation
