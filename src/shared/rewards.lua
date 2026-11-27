-- Inventory may replicate just before the matching death signal. Keep a short
-- pre-increase candidate, then freeze once the caller confirms the target death.
local Rewards = {}
local RECENT_SECONDS = 2
local MINIMUM_SETTLE_SECONDS, QUIET_SECONDS = 2, 1.2

local function valid(amount)
    return type(amount) == "number" and amount == amount and amount >= 0 and amount < math.huge
end

function Rewards.new(initial, clock)
    local now = type(clock) == "function" and clock or os.clock
    local tracker = {amount = valid(initial) and math.floor(initial) or nil, candidate = nil, confirmed = false}

    function tracker:observe(amount, at)
        if not valid(amount) then return self.amount end
        amount = math.floor(amount)
        at = tonumber(at) or now()
        if self.amount ~= nil then
            if amount < self.amount then
                -- Consumption breaks a pending reward delta; never reuse it.
                self.candidate = nil
            elseif amount > self.amount then
                -- Preserve the before value when one reward arrives in chunks.
                local recent = self.candidate and at >= self.candidate.at and at - self.candidate.at <= RECENT_SECONDS
                self.candidate = {before = recent and self.candidate.before or self.amount, amount = amount,
                    at = recent and self.candidate.at or at}
            end
        end
        self.amount = amount
        if self.confirmed and (self.maximum == nil or amount > self.maximum) then
            self.maximum, self.rewardChangedAt = amount, at
        end
        return amount
    end

    function tracker:latest() return self.amount end

    function tracker:positiveRecent(at)
        at = tonumber(at) or now()
        local candidate = self.candidate
        if candidate and at >= candidate.at and at - candidate.at <= RECENT_SECONDS
            and self.amount and self.amount > candidate.before then
            return true, candidate.before, self.amount
        end
        return false
    end

    function tracker:baseline(at)
        if self.confirmed then return self.frozen end
        local positive, before = self:positiveRecent(at)
        return positive and before or self.amount
    end

    function tracker:confirm(at)
        if not self.confirmed then
            at = tonumber(at) or now()
            self.frozen = self:baseline(at)
            self.confirmed = true
            self.maximum, self.confirmedAt, self.rewardChangedAt = self.amount, at, at
        end
        return self.frozen
    end

    function tracker:result()
        local known = self.confirmed and self.frozen ~= nil and self.maximum ~= nil
        return known and math.max(0, self.maximum - self.frozen) or nil, known
    end

    function tracker:settled(at)
        at = tonumber(at) or now()
        local gained, known = self:result()
        -- Keep the pre-death inventory high-water mark if stingers are consumed
        -- afterward, and allow delayed reward chunks to extend the quiet window.
        return known and gained > 0 and at - self.confirmedAt >= MINIMUM_SETTLE_SECONDS
            and at - self.rewardChangedAt >= QUIET_SECONDS
    end

    return tracker
end

return Rewards
