-- Optional Main search uses the same allocation/discovery leases as a Searcher.
local Solo={}
function Solo.new(ctx,watcher,filters)
    local self={nextAt=0,token=nil,nextHop=nil,publishId=ctx:id(),skip=false,entered=os.clock()}
    local function refill(lease)
        if not lease or self.refilling then return end
        self.refilling=true
        ctx:spawn('solo:discovery',function(t)
            local url='https://games.roblox.com/v1/games/1537690962/servers/Public?sortOrder=Asc&excludeFullGames=true&limit=100'
            if lease.cursor and lease.cursor~=''then url=url..'&cursor='..ctx.services.HttpService:UrlEncode(lease.cursor)end
            local response,status=ctx:request({Url=url,Method='GET',Timeout=10})
            local candidates,cursor,cooldown={},'',5
            if status==200 then
                local ok,page=pcall(ctx.services.HttpService.JSONDecode,ctx.services.HttpService,response.Body or response.body or '')
                if ok and type(page.data)=='table'then
                    for _,server in ipairs(page.data)do
                        if #candidates>=100 then break end
                        if type(server.id)=='string'and #server.id==36 and tonumber(server.playing)and tonumber(server.maxPlayers)and server.playing<server.maxPlayers then candidates[#candidates+1]={jobId=server.id,playing=server.playing,maxPlayers=server.maxPlayers}end
                    end
                    cursor=page.nextPageCursor or '';cooldown=0
                end
            elseif status==429 then cooldown=30 end
            if t.alive()then ctx:rpc('discovery',{token=lease.token,candidates=candidates,cursor=cursor,cooldownSeconds=cooldown},2)end
            self.refilling=false
        end)
    end
    function self:step()
        if ctx.config.dontHop~=false then return end
        local search=filters.get(ctx);ctx.config.minimumHopSeconds=search.hopDelay
        if os.clock()>=self.nextAt and not self.nextHop then
            self.nextAt=os.clock()+0.75
            local allocation=ctx:rpc('allocate',{requestId=ctx:id(),jobId=game.JobId,reservationToken=self.token,skipCurrent=self.skip,maxInServer=search.maxInServer},2)
            if allocation and allocation.ok then
                self.token=allocation.reservationToken
                if allocation.jobId then self.nextHop={jobId=allocation.jobId,token=allocation.token,expiresAt=allocation.expiresAt}end
                refill(allocation.refill)
            elseif allocation then self.token=nil;self.skip=true end
        end
        local model,h,level=watcher:get()
        if model and filters.accept(model,level,search)and self.token then
            local published=ctx:rpc('publish',{requestId=self.publishId,jobId=game.JobId,reservationToken=self.token,level=level,gifted=filters.gifted(model),hold=true},2)
            if published and published.ok then
                local claim=ctx:rpc('claim',{requestId=ctx:id(),eventId=published.eventId},2)
                if claim and claim.ok and claim.eventId then ctx.currentClaim=claim;ctx.claimLost=false;return true end
            end
        elseif self.nextHop and (watcher:ready()or os.clock()-self.entered>10)and ctx:readyForTeleport()then
            if tonumber(self.nextHop.expiresAt or 0)<=ctx:now()+5 then self.nextHop=nil;return end
            ctx:setStatus('SEARCHING_SOLO','No room report · Main is searching')
            local started=ctx:teleport(self.nextHop.jobId,{})
            if started then while ctx:alive()and ctx.teleporting do ctx:wait(.1)end end
        end
    end
    return self
end
return Solo
