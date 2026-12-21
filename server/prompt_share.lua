-- ============================================
-- Shared prompts: what happens on a prompt, told to the players near it
-- ============================================
--
-- A player's game tells this file what happens on a prompt they pressed (client/prompt_share.lua): its work starting and
-- what it says, how far it has got, its end, and the colour and words of how it went. This file keeps what is going on
-- each prompt and tells the players near it, and anyone who comes near while it is still going (every CATCH_UP_MS). It
-- is only what players see: what the press does is decided where it always was.
--
-- Checked: the player must be near the prompt they speak of (`near`); a hand's pace (rateLimit); ids of the shape
-- prompts have; words cut short (params); at most MAX_LIVE works of theirs going at once. A player who leaves has
-- theirs ended for everyone.
--
-- A prompt is named as every game knows it ('act:...' or 'veh_<part>@<netId>', client/prompt_share.lua); an option by its
-- id on that prompt. Nothing else on the server calls into this file: its only door is the secure event below.

local PromptShare = {}

local TELL_RANGE_M = 40.0   -- players this close to a prompt are told what happens on it
local NEAR_M = 30.0         -- the player telling must be this close to the prompt they speak of
local CATCH_UP_MS = 500     -- how often players who have just come near are told what is going on
local MAX_LIVE = 8          -- works one player may have going at once
local FLASH_MS = 1500       -- how long a colour is worth showing to someone who comes near after it
local MAX_SAY_MS = 6000     -- the longest words are kept for someone who comes near after them
local ID_SHAPE = '^[%w_%-:/#%+@%.]+$'
local OWNER_SHAPE = '^[%w_%-%.]+$'
local EVENT = 'whip_core:client:promptShare'

-- [key] = { x, y, z, bucket, work = { [opt] = what it says }, says = { [opt] = { flash, status } },
--           told = { [source] = true } }: every prompt with something going on, and who has been told of it.
local live = {}
local works = {}            -- [source] = how many works they have going

-- ============================================
-- Telling
-- ============================================

local fresh = {}            -- the players gather has just caught up, reused: [source] = true

--- Everyone near the prompt who has not been told of it yet: told what is going on there now (not their own), and
--- listed in `fresh`.
local function gather(key, e)
    for id in pairs(fresh) do fresh[id] = nil end
    for _, idStr in ipairs(GetPlayers()) do
        local id = tonumber(idStr)
        if id and not e.told[id] and GetPlayerRoutingBucket(id) == e.bucket and IsPlayerNear(id, e.x, e.y, e.z, TELL_RANGE_M) then
            e.told[id] = true
            fresh[id] = true
            for opt, w in pairs(e.work) do
                if w.from ~= id then TriggerClientEvent(EVENT, id, key, opt, 'work', w) end
            end
            local now = GetGameTimer()
            for opt, s in pairs(e.says) do
                if s.flash and s.flash.from ~= id and s.flash.untilAt > now then
                    TriggerClientEvent(EVENT, id, key, opt, 'flash', s.flash)
                end
                local st = s.status
                if st and st.from ~= id and st.untilAt > now then
                    st.ms = st.untilAt - now
                    TriggerClientEvent(EVENT, id, key, opt, 'status', st)
                end
            end
        end
    end
end

--- One change, told to everyone near and everyone told before, but the player it came from. (One near for the first
--- time is caught up instead, which has the change in it already.)
local function tell(key, e, opt, op, msg)
    gather(key, e)
    for id in pairs(e.told) do
        if id ~= msg.from and not fresh[id] then TriggerClientEvent(EVENT, id, key, opt, op, msg) end
    end
end

-- ============================================
-- What a player's game reports
-- ============================================

--- What the blocks list names, of the shape option ids have.
local function cleanBlocks(list)
    local out = {}
    for _, id in ipairs(list) do
        if id:match(ID_SHAPE) then out[#out + 1] = id end
    end
    return out
end

--- One change on a prompt, from the player who pressed it (the secure event below has checked its shape and that they
--- are near it).
---@param src number
---@param key string   the prompt, as every game knows it
---@param opt string   the option, by its id on the prompt
---@param op string    'work' | 'progress' | 'end' | 'flash' | 'status'
---@param at table     where the prompt is: { x, y, z }
---@param v table      what it carries: { text, p, r, g, b, ms, all, blocks, owner }
function PromptShare.report(src, key, opt, op, at, v)
    if not key:match(ID_SHAPE) or not opt:match(ID_SHAPE) then return end
    -- Only an action's prompt or a car part's: never one of whip's own (a door's), which every game keeps itself.
    if key:sub(1, 4) ~= 'act:' and key:sub(1, 4) ~= 'veh_' then return end

    local e = live[key]
    if not e then
        -- Nothing going on there: nothing to move on or end.
        if op == 'progress' or op == 'end' then return end
        e = { work = {}, says = {}, told = {} }
        live[key] = e
    end
    e.x, e.y, e.z = at.x, at.y, at.z
    e.bucket = GetPlayerRoutingBucket(src)

    local owner = v.owner
    if owner ~= '' and not owner:match(OWNER_SHAPE) then owner = '' end
    local msg = { from = src, text = v.text, p = v.p, r = v.r, g = v.g, b = v.b, ms = v.ms, all = v.all == true,
                  blocks = cleanBlocks(v.blocks), owner = owner }
    local w = e.work[opt]

    if op == 'work' then
        if not (w and w.from == src) then
            if (works[src] or 0) >= MAX_LIVE then return end
            -- Another player's on the same option: the newest stands.
            if w then works[w.from] = math.max(0, (works[w.from] or 1) - 1) end
            works[src] = (works[src] or 0) + 1
        end
        e.work[opt] = msg
    elseif op == 'progress' then
        if not (w and w.from == src) then return end
        w.p = msg.p
    elseif op == 'end' then
        if not (w and w.from == src) then return end
        e.work[opt] = nil
        works[src] = math.max(0, (works[src] or 1) - 1)
    else
        local s = e.says[opt]
        if not s then
            s = {}
            e.says[opt] = s
        end
        msg.untilAt = GetGameTimer() + (op == 'flash' and FLASH_MS or math.min(msg.ms, MAX_SAY_MS))
        s[op] = msg
    end
    tell(key, e, opt, op, msg)
end

SecureEvent('whip_core:server:promptShare', {
    -- A hand's pace: a work's progress a few times a second, a menu's presses, several prompts at once.
    rateLimit = 50,
    burst = 20,
    sheet = 'light',
    -- Some prompts are used while downed (AddAction's `alive = false`).
    whileDead = true,
    near = { at = function(_, _, _, _, _, at) return at.x, at.y, at.z end, range = NEAR_M },
    params = {
        { 'key', 'string', 160 },
        { 'opt', 'string', 160 },
        { 'op', 'enum', { 'work', 'progress', 'end', 'flash', 'status' } },
        { 'at', 'record', {
            { 'x', 'number', -20000, 20000 }, { 'y', 'number', -20000, 20000 }, { 'z', 'number', -2000, 5000 },
        } },
        { 'v', 'record', {
            { 'text', 'string', 80, '' },
            { 'p', 'number', -1, 1, -1 },
            { 'r', 'int', 0, 255, 255 }, { 'g', 'int', 0, 255, 255 }, { 'b', 'int', 0, 255, 255 },
            { 'ms', 'int', 0, 10000, 0 },
            { 'all', 'bool', false },
            { 'blocks', 'list', { 'id', 'string', 160 }, 40 },
            { 'owner', 'string', 64, '' },
        } },
    },
}, function(source, _, key, opt, op, at, v)
    PromptShare.report(source, key, opt, op, at, v)
end)

-- ============================================
-- Catching up, and forgetting
-- ============================================

-- Players who have come near a prompt with something going on are told of it; what has ended and had its moment is
-- forgotten.
Every('shared prompts', CATCH_UP_MS, function()
    if next(live) == nil then return end
    local now = GetGameTimer()
    for key, e in pairs(live) do
        for opt, s in pairs(e.says) do
            if s.flash and s.flash.untilAt <= now then s.flash = nil end
            if s.status and s.status.untilAt <= now then s.status = nil end
            if not s.flash and not s.status then e.says[opt] = nil end
        end
        if next(e.work) == nil and next(e.says) == nil then
            live[key] = nil
        else
            gather(key, e)
        end
    end
end)

-- A player who leaves: their work ends for everyone who was told of it.
AddEventHandler('playerDropped', function()
    local src = source
    works[src] = nil
    for key, e in pairs(live) do
        e.told[src] = nil
        for opt, w in pairs(e.work) do
            if w.from == src then
                e.work[opt] = nil
                for id in pairs(e.told) do TriggerClientEvent(EVENT, id, key, opt, 'end', { from = src }) end
            end
        end
    end
end)
