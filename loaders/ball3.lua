local revision=tostring(os.time())
local bundle=game:HttpGet("https://raw.githubusercontent.com/AttackerDestiny/ball3/main/unified_support.lua?v="..revision)
local settingsLine=[==[local settings = {url="https://lwkfvsudzhmjzhkxbugo.supabase.co",key="sb_publishable_eWz5Y09-YPXyyfcVvwhxaA_sDPQA0yt",buildId="ball3-independent-v1",setupKeys={killer="cc0282b5f52ca588e4411c1b2e53aa94ce5df12f604743e00b985fc2f6413480",searcher="08295a1fdffef43dbf548da263b22b675529a5cb7139116b9ff310d6197fd34c"}}]==]
settingsLine=settingsLine:gsub('buildId="[^"]+"',function()return 'buildId="ball3-'..game:GetService("HttpService"):GenerateGUID(false)..'"'end)
local source=settingsLine.."\n"..bundle
local compiled=assert(loadstring(source,"ball3"))
local app=getgenv().__VICHOP_APPLICATION
if app and app.ctx and app.ctx.config.url~="https://lwkfvsudzhmjzhkxbugo.supabase.co" then
    if app.runtime then app.runtime:stop("backend_changed") end
    app.ctx:stop("backend_changed")
end
getgenv().__VICHOP_UNIFIED_SOURCE=source
return compiled()
