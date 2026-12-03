local revision = tostring(os.time())
local published = game:HttpGet("https://wzmtrhfcogpxiekknvjk.supabase.co/storage/v1/object/public/vichop-loaders/43d76005ea3be48ecf7ea54f95604b32f5b02cd8d1f2e017/vichop.lua?v=" .. revision)
local settings = assert(published:match("(local settings = [^\r\n]+)"), "Deployment settings unavailable")
local bundle = game:HttpGet("https://raw.githubusercontent.com/AttackerDestiny/ball3/main/unified_support.lua?v=" .. revision)
local build = game:GetService("HttpService"):GenerateGUID(false)
settings = settings:gsub('buildId="[^"]+"', function() return 'buildId="ball3-' .. build .. '"' end)
local source = settings .. "\n" .. bundle
local compiled = assert(loadstring(source, "ball3"))
getgenv().__VICHOP_UNIFIED_SOURCE = source
return compiled()
