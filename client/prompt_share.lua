-- ============================================
-- Shared prompts: what happens on a prompt, shown on the games of the players near it
-- ============================================
--
-- An action's work, how far it has got and how it went (client/actions.lua: `working`, ctx.progress, ctx.succeed / warn /
-- fail, ctx.flash, ctx.status) show on the game of the player who pressed. Through here they show on the game of every
-- player near that prompt too: this game tells the server (whip_core:server:promptShare, server/prompt_share.lua), and the
-- server tells the players near the prompt, and anyone who comes near while it is still going. An action has nothing to
-- do for it: it is shared unless it says `shared = false`. Never shared: ctx.refuse (why THIS player could not: theirs
-- alone, as a door's refusal is), which option a player has selected, typing into a prompt, and the F1 wheel.
--
-- The same prompt on every game: one at a spot, or on a prop of a model (known by where the prop stands), has the same id
-- everywhere. One riding a networked thing is known by its id and that thing's netId ('act:...@<netId>'), as handles
-- differ; a car part's by the part and the car's netId ('veh_<part>@<netId>'). A prompt on a thing only this game has (a
-- local prop), or an aimed-at one, is not shared.
--
-- Another player's work shows as this game's own does (its ring, its text, how far, what it greys out), and a press on it
-- says what is going on (Interactions.setRemoteWorking). It is cancelled here only when its option lets other players
-- (`anyoneCancels`): then its onCancel runs on this game, which asks its own server; nothing of it is sent from here. This
-- game's own work on an option always stands over another player's.

PromptShare = {}

local PROGRESS_EVERY_MS = 250    -- a work's progress is sent this often at most; the latest always goes
local NONE = -1                  -- "no progress" (its ring runs round) on the wire, where nil would cut what follows

-- ============================================
-- The same prompt on every game
-- ============================================

--- A networked entity's netId, or nil for one only this game has.
local function netOf(ent)
    if not ent or ent == 0 or not DoesEntityExist(ent) then return nil end
    if not NetworkGetEntityIsNetworked(ent) then return nil end
    local n = NetworkGetNetworkIdFromEntity(ent)
    if not n or n == 0 then return nil end
    return n
end

--- The entity a netId names on this game, or nil while it is not here.
local function entOf(net)
    if not net or not NetworkDoesNetworkIdExist(net) then return nil end
    local e = NetworkGetEntityFromNetworkId(net)
    if not e or e == 0 or not DoesEntityExist(e) then return nil end
    return e
end

--- The name every game knows a prompt by, or nil when it cannot be shared.
---@param pid string  the prompt's id on this game
---@return string|nil
function PromptShare.keyOf(pid)
    if type(pid) ~= 'string' then return nil end
    -- A car part's prompt (client/vehicle_prompts.lua): the part, then the car's handle here.
    local part, handle = pid:match('^veh_(.+)_(%d+)$')
    if part then
        local net = netOf(tonumber(handle))
        return net and ('veh_%s@%d'):format(part, net) or nil
    end
    local kind, ent = Actions.promptPlace(pid)
    if kind == 'place' then return pid end
    if kind == 'entity' then
        local net = netOf(ent)
        return net and ('%s@%d'):format(pid, net) or nil
    end
    return nil
end

--- The prompt a shared name is on this game, or nil while what it is on is not here.
---@param key string
---@return string|nil
local function pidOf(key)
    local part, net = key:match('^veh_(.+)@(%d+)$')
    if part then
        local veh = entOf(tonumber(net))
        return veh and ('veh_%s_%d'):format(part, veh) or nil
    end
    local pid, n = key:match('^(act:.+)@(%d+)$')
    if pid then
        local ent = entOf(tonumber(n))
        if not ent then return nil end
        local kind, mine = Actions.promptPlace(pid)
        -- The same action may ride another thing on this game: only on that one.
        if kind == 'entity' and mine == ent then return pid end
        return nil
    end
    if key:sub(1, 4) == 'act:' then return key end
    return nil
end

-- ============================================
-- Telling the server (this game's work)
-- ============================================

--- A share of one press: what the server is told of it. nil when its prompt cannot be shared.
---@param pid string    the prompt
---@param opt string    the option, by its id on the prompt
---@param owner string  the resource whose action it is
---@return table|nil
function PromptShare.begin(pid, opt, owner)
    local key = PromptShare.keyOf(pid)
    if not key then return nil end
    return { key = key, pid = pid, opt = opt, owner = owner }
end

--- What a message carries: every field, so the server checks one shape (server/prompt_share.lua).
local function payload(text, p, r, g, b, ms, all, blocks, owner)
    return { text = text or '', p = p or NONE, r = r or 255, g = g or 255, b = b or 255, ms = ms or 0,
             all = all == true, blocks = blocks or {}, owner = owner or '' }
end

--- Send one change. Where the prompt is goes with it: the server checks this player is near it, and tells those near.
local function send(s, op, v)
    local d = Interactions.getAll()[s.pid]
    if d and d.x then s.x, s.y, s.z = d.x, d.y, d.z end
    if not s.x then return end
    TriggerServerEvent('whip_core:server:promptShare', s.key, s.opt, op, { x = s.x, y = s.y, z = s.z }, v)
end

--- The work started, or says something new.
---@param blocks true|table|nil  what it keeps back: true for every other option, or a set ([option id] = true)
function PromptShare.work(s, text, blocks)
    s.ended = nil
    local all, list = blocks == true, {}
    if type(blocks) == 'table' then
        for id in pairs(blocks) do list[#list + 1] = id end
    end
    send(s, 'work', payload(text, s.p, nil, nil, nil, nil, all, list, s.owner))
end

local function sendProgress(s)
    s.sentAt = GetGameTimer()
    send(s, 'progress', payload(nil, s.p))
end

--- How far the work has got (0..1; nil: its ring runs round). Sent a few times a second at most, the latest always.
function PromptShare.progress(s, p)
    p = tonumber(p)
    s.p = p and math.max(0.0, math.min(1.0, p)) or nil
    if s.due then return end   -- a send is waiting already: it takes the latest
    local wait = s.sentAt and (s.sentAt + PROGRESS_EVERY_MS - GetGameTimer()) or 0
    if wait <= 0 then
        sendProgress(s)
        return
    end
    s.due = true
    SetTimeout(wait, function()
        s.due = nil
        if not s.ended then sendProgress(s) end
    end)
end

--- The work ended.
function PromptShare.stop(s)
    s.ended = true
    s.p = nil
    send(s, 'end', payload())
end

--- A colour on the option's circle (how it went, or ctx.flash).
function PromptShare.flash(s, r, g, b)
    send(s, 'flash', payload(nil, nil, tonumber(r), tonumber(g), tonumber(b)))
end

--- Something said in the option's label for `ms`.
function PromptShare.status(s, text, ms)
    send(s, 'status', payload(tostring(text or ''), nil, nil, nil, nil, tonumber(ms) or 2000))
end

-- ============================================
-- Showing another player's (from the server)
-- ============================================

-- Where another player's work went on this game, so its end finds it even once what it was on has gone: [key] =
-- { [opt] = pid }.
local applied = {}
-- What arrived for a prompt that is not here yet (a car not streamed in, a prop not yet found), put on it as it
-- appears (Interactions.register calls PromptShare.appeared while `waiting` is set): [key] = { work = { [opt] = v },
-- says = { [opt] = { flash = v, status = v } } }, each `say` with `untilAt`.
local pending = {}
PromptShare.waiting = false

local function byOf(from) return 'remote:' .. tostring(from) end

--- What a work keeps back, as the engine takes it.
local function blocksOf(v)
    if v.all == true then return true end
    if type(v.blocks) ~= 'table' or #v.blocks == 0 then return nil end
    local set = {}
    for _, id in ipairs(v.blocks) do set[id] = true end
    return set
end

local function progressOf(v)
    local p = tonumber(v.p)
    if p == nil or p < 0 then return nil end
    return p
end

local function putWork(pid, key, opt, v)
    if Interactions.setRemoteWorking(pid, opt, v.text, byOf(v.from), v.owner ~= '' and v.owner or nil, blocksOf(v),
            progressOf(v)) then
        local a = applied[key]
        if not a then
            a = {}
            applied[key] = a
        end
        a[opt] = pid
    end
end

local function putSay(pid, opt, op, v, ms)
    if op == 'flash' then
        Interactions.flash(pid, v.r, v.g, v.b, opt)
    else
        Interactions.setStatus(pid, v.text, ms, opt)
    end
end

--- Drop what is waiting and has nothing left in it.
local function tidy(key)
    local w = pending[key]
    if not w then return end
    local now = GetGameTimer()
    for opt, s in pairs(w.says) do
        if s.flash and s.flash.untilAt <= now then s.flash = nil end
        if s.status and s.status.untilAt <= now then s.status = nil end
        if not s.flash and not s.status then w.says[opt] = nil end
    end
    if next(w.work) == nil and next(w.says) == nil then pending[key] = nil end
    PromptShare.waiting = next(pending) ~= nil
end

local function waitFor(key)
    local w = pending[key]
    if not w then
        w = { work = {}, says = {} }
        pending[key] = w
        PromptShare.waiting = true
    end
    return w
end

--- Put what waited for a prompt on it, now that it is here.
local function putWaiting(pid)
    if not next(pending) then return end
    -- What has had its moment goes first (a few at most wait at once).
    for k in pairs(pending) do tidy(k) end
    if not next(pending) then return end
    local key = PromptShare.keyOf(pid)
    if not key then return end
    local w = pending[key]
    if not w then return end
    pending[key] = nil
    PromptShare.waiting = next(pending) ~= nil
    for opt, v in pairs(w.work) do putWork(pid, key, opt, v) end
    local now = GetGameTimer()
    for opt, s in pairs(w.says) do
        if s.flash and s.flash.untilAt > now then putSay(pid, opt, 'flash', s.flash, 0) end
        if s.status and s.status.untilAt > now then putSay(pid, opt, 'status', s.status, s.status.untilAt - now) end
    end
end

--- A prompt was registered (client/interact.lua): anything waiting for it goes on it. On the next tick, so the action
--- that registered it has finished mounting and its prompt can be named.
function PromptShare.appeared(pid)
    SetTimeout(0, function() putWaiting(pid) end)
end

--- What happened on a prompt, from another player: `op` 'work' | 'progress' | 'end' | 'flash' | 'status', and what it
--- carries (server/prompt_share.lua; `from` is that player).
RegisterNetEvent('whip_core:client:promptShare', function(key, opt, op, v)
    if type(key) ~= 'string' or type(opt) ~= 'string' or type(v) ~= 'table' then return end
    local pid = pidOf(key)

    if op == 'work' then
        if pid then putWork(pid, key, opt, v) else waitFor(key).work[opt] = v end
    elseif op == 'progress' then
        local a = applied[key]
        local at = a and a[opt]
        if at then Interactions.setWorkProgress(at, opt, progressOf(v), byOf(v.from)) end
        local w = pending[key]
        local held = w and w.work[opt]
        if held then held.p = v.p end
    elseif op == 'end' then
        local a = applied[key]
        local at = a and a[opt]
        if at then
            Interactions.endWorking(at, opt, byOf(v.from))
            a[opt] = nil
            if next(a) == nil then applied[key] = nil end
        end
        local w = pending[key]
        if w then
            w.work[opt] = nil
            tidy(key)
        end
    elseif op == 'flash' or op == 'status' then
        local ms = tonumber(v.ms) or 0
        if pid and Interactions.getAll()[pid] then
            putSay(pid, opt, op, v, ms)
        else
            local s = waitFor(key).says
            s[opt] = s[opt] or {}
            v.untilAt = GetGameTimer() + math.max(ms, 1500)
            s[opt][op] = v
        end
    end
end)
