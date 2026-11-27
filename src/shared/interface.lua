-- Pure responsive layout: preserve physical touch sizes instead of shrinking text.
local Interface = {}
function Interface.layout(width,height)
    local w=math.max(240,math.min(740,width-24))
    local h=math.max(220,math.min(600,height-40))
    return {width=w,height=h,compact=width<620,sidebar=width<620 and 0 or 172,minTap=44}
end
function Interface.pick(value,allowed,fallback)
    for _,entry in ipairs(allowed or {})do if entry==value then return value end end
    return fallback or (allowed and allowed[1])
end
return Interface
