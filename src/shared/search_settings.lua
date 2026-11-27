local Search={}
Search.defaults={minLevel=1,maxLevel=20,onlyGifted=false,maxInServer=5,hopDelay=4}
function Search.get(ctx)
    local source=ctx.config.search or {}
    if ctx.role=='searcher'and ctx.config.useMainSettings~=false and ctx.roomSettings then source=ctx.roomSettings end
    local result={}
    for k,v in pairs(Search.defaults)do result[k]=source[k]==nil and v or source[k]end
    return result
end
function Search.gifted(model)
    local v=model and (model:FindFirstChild('Gifted')or model:FindFirstChild('IsGifted'))
    return model and (model:GetAttribute('Gifted')==true or model:GetAttribute('IsGifted')==true or(v and v.Value==true)or model.Name:lower():find('gifted',1,true)~=nil)or false
end
function Search.accept(model,level,settings)
    if not model then return false end
    if level and(level<settings.minLevel or level>settings.maxLevel)then return false end
    if not level and(settings.minLevel>1 or settings.maxLevel<20)then return false end
    if settings.onlyGifted and not Search.gifted(model)then return false end
    return true
end
return Search
