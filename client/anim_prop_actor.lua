-- ============================================
-- Animated props, the actor's side
-- ============================================
--
-- An actor using an animated prop (shared/director/anim_props.lua), on the game that runs its ped: one of whip's NPCs
-- (its Use Animated Prop task: client/npcs.lua) or a player (the Use Animated Prop card: client/anim_prop_use.lua). The
-- prop's own side, on every game, is client/anim_props.lua. Two parts, each answering a look ({ check } that says
-- 'done', or { failed }) and going on only while `still()` answers the ped (still this game's, still on this job):
--
--   AnimPropActor.walk  onto the spot the animation starts from (p.at): on the paths to a point a metre behind it
--                       (p.pre), then straight on, facing its way. Not there within its line-up time, or no nearer for
--                       STUCK_MS, it is put there: faded out, moved, faded in (every game sees it: NetworkFadeOutEntity).
--   AnimPropActor.play  the beat from the server's moment (p.startAt, the server's clock: client/clock.lua), by the
--                       entry's kind:
--     clips     on its spot exactly, then each clip at its moment, the last held at its end
--     scene     on its spot, then each clip played in the game's scene as it was made (p.scene: the scene's place in the
--               world; TaskPlayAnimAdvanced from the clip's own start there), so the ped is exactly where the scene has
--               it, and the prop and its items on every game follow it; the last held at its end
--     scenario  GTA's own use of the prop (TaskStartScenarioAtPosition at its spot: its own way in and its loop; a seat
--               is sat into), and its own way out once its time is up
--   A game that takes the ped over part-way starts what plays then, where it is.

AnimPropActor = {}

local ON_M, FACE_DEG = 0.15, 12.0       -- on its spot: this near, facing its way to this
local STUCK_MS, STUCK_M = 3000, 0.25    -- no nearer by this in this long: stuck
local SNAP_M, FADE_M = 0.6, 1.5         -- the beat finds it this near its spot: moved there; this far: faded there
local EXIT_MS = 2500                    -- a scenario's own way out, once its time is up
local RELEASE_MAX_MS = 60000            -- a scene's dictionary is let go of by this long after its beat, held or not
local GAIT = { walk = 1.0, run = 2.0, sprint = 3.0 }
-- A scene's clip: held at its end, the ped where the clip has it rather than where physics would push it, from the
-- clip's own start in the scene (AF_HOLD_LAST_FRAME | AF_OVERRIDE_PHYSICS | AF_EXTRACT_INITIAL_OFFSET).
local SCENE_FLAGS = 2 | 1024 | 4096

--- Put a ped on a spot, faded out and in (every game sees the fade). Waits.
local function fadeOnto(ped, at)
    NetworkFadeOutEntity(ped, false, true)
    Wait(350)
    if not DoesEntityExist(ped) then return end
    ClearPedTasksImmediately(ped)
    SetEntityCoordsNoOffset(ped, at.x + 0.0, at.y + 0.0, at.z + 0.0, false, false, false)
    SetEntityHeading(ped, (at.heading or 0.0) + 0.0)
    NetworkFadeInEntity(ped, true)
end

local function flatTo(ped, at)
    local c = GetEntityCoords(ped)
    local dx, dy = c.x - at.x, c.y - at.y
    return math.sqrt(dx * dx + dy * dy)
end

local function headingOff(ped, h)
    return math.abs((GetEntityHeading(ped) - h + 540.0) % 360.0 - 180.0)
end

--- Walk onto the spot (the header's walk). `left`: ms the step has.
---@param ped number
---@param p table      { at, pre, pace, lineUpMs }
---@param left number
---@param still function
function AnimPropActor.walk(ped, p, left, still)
    local at, pre = p.at, p.pre
    local look = {}
    local deadline = GetGameTimer() + math.max(500, math.min(left, tonumber(p.lineUpMs) or left))
    look.check = function() return look.state end
    CreateThread(function()
        local gait = GAIT[p.pace] or 1.0
        local leg = flatTo(ped, at) > 2.0 and 'pre' or 'onto'
        local best, bestAt = math.huge, GetGameTimer()
        local issued = nil
        while true do
            local me = still()
            if not me then return end
            ped = me
            local now = GetGameTimer()
            local target = leg == 'pre' and pre or at
            local d = flatTo(ped, target)
            if d < best - STUCK_M then best, bestAt = d, now end
            if now >= deadline or (leg ~= 'turn' and now - bestAt >= STUCK_MS) then
                fadeOnto(ped, at)
                look.state = 'done'
                return
            end
            if leg == 'pre' then
                if issued ~= 'pre' then
                    TaskFollowNavMeshToCoord(ped, pre.x, pre.y, pre.z, gait, -1, 0.3, 0, at.heading or 0.0)
                    issued = 'pre'
                end
                if d < 0.6 or flatTo(ped, at) < 1.2 then leg, best, bestAt = 'onto', math.huge, now end
            elseif leg == 'onto' then
                if issued ~= 'onto' then
                    TaskGoStraightToCoord(ped, at.x, at.y, at.z, 1.0, -1, at.heading or 0.0, 0.05)
                    issued = 'onto'
                end
                if d <= ON_M then
                    TaskAchieveHeading(ped, at.heading or 0.0, 1000)
                    leg, issued = 'turn', 'turn'
                end
            elseif headingOff(ped, at.heading or 0.0) <= FACE_DEG then
                look.state = 'done'
                return
            end
            Wait(100)
        end
    end)
    return look
end

--- On its spot exactly, before the beat starts (one taking it over part-way is left where the clip has it).
local function onSpot(ped, at)
    local d = flatTo(ped, at)
    if d > FADE_M then
        fadeOnto(ped, at)
    elseif d > 0.02 or headingOff(ped, at.heading or 0.0) > 1.0 then
        ClearPedTasks(ped)
        if d > SNAP_M then
            SetEntityCoordsNoOffset(ped, at.x + 0.0, at.y + 0.0, at.z + 0.0, false, false, false)
        else
            local c = GetEntityCoords(ped)
            SetEntityCoordsNoOffset(ped, at.x + 0.0, at.y + 0.0, c.z, false, false, false)
        end
        SetEntityHeading(ped, (at.heading or 0.0) + 0.0)
    end
end

--- A scenario's beat: GTA's own use of the prop for its time, then its own way out.
local function playScenario(ped, e, p, startAt, endAt, still)
    while Clock.now() < startAt do
        if not still() then return end
        Wait(0)
    end
    ped = still()
    if not ped or Clock.now() >= endAt then return end
    local at = p.at
    TaskStartScenarioAtPosition(ped, e.scenario, at.x + 0.0, at.y + 0.0, at.z + 0.0, (at.heading or 0.0) + 0.0, -1,
        e.sit == true, false)
    while Clock.now() < endAt do
        if not still() then return end
        Wait(100)
    end
    ped = still()
    if ped then ClearPedTasks(ped) end   -- (its own way out)
end

--- One clip of a beat, from `ph` (0..1) of it: in the scene's place for a scene, where the ped stands for the rest.
local function playClip(ped, e, i, c, ph, scene)
    local blend = i == 1 and 8.0 or (tonumber(e.blendIn) or 4.0)
    if scene then
        TaskPlayAnimAdvanced(ped, e.dict, c.clip, scene.x + 0.0, scene.y + 0.0, scene.z + 0.0, 0.0, 0.0,
            (scene.heading or 0.0) + 0.0, blend, -4.0, -1, SCENE_FLAGS, ph, 2, 0)
    else
        -- (Held at its end, AF_HOLD_LAST_FRAME: the next clip takes over from there, the last stays till the next step.)
        TaskPlayAnim(ped, e.dict, c.clip, blend, -4.0, -1, 2, ph, false, false, false)
    end
end

--- Play the beat (the header's play).
---@param ped number
---@param p table      { anim, at, scene, startAt }
---@param still function
function AnimPropActor.play(ped, p, still)
    local e = DirectorAnimProps.get(p.anim)
    local look = {}
    if not e or not DirectorAnimProps.plays(p.anim) then
        look.failed = true
        return look
    end
    if not Clock.synced() then Clock.sync() end   -- (the beat is timed by the server's clock)
    local startAt = tonumber(p.startAt) or Clock.now()
    local endAt = startAt + DirectorAnimProps.lengthMs(p.anim)
    local kind = DirectorAnimProps.kind(p.anim)
    if kind == 'scenario' then
        look.check = function() return Clock.now() >= endAt + EXIT_MS and 'done' or nil end
        CreateThread(function() playScenario(ped, e, p, startAt, endAt, still) end)
        return look
    end
    local scene = kind == 'scene' and type(p.scene) == 'table' and p.scene or nil
    look.check = function() return Clock.now() >= endAt and 'done' or nil end
    --- Each clip from its moment; returns as soon as the actor is let go of.
    local function clips()
        ped = still()
        if not ped then return end
        if Clock.now() < startAt then onSpot(ped, p.at) end
        for i, c in ipairs(e.clips) do
            local from = startAt + math.floor((tonumber(c.at) or 0) * 1000)
            local nxt = e.clips[i + 1]
            local to = nxt and startAt + math.floor((tonumber(nxt.at) or 0) * 1000) or endAt
            if Clock.now() < to then
                while Clock.now() < from do
                    if not still() then return end
                    Wait(0)
                end
                ped = still()
                if not ped then return end
                local len = math.max(1, (tonumber(c.len) or 1) * 1000)
                local ph = math.max(0.0, math.min(0.99, (Clock.now() - from) / len))
                playClip(ped, e, i, c, ph, scene)
                if ph > 0.02 then
                    Wait(0)
                    if still() then SetEntityAnimCurrentTime(ped, e.dict, c.clip, ph) end
                end
            end
        end
    end
    CreateThread(function()
        if not LoadAnimDict(e.dict, 3000) then look.failed = true return end
        clips()
        -- Its dictionary let go of once the ped plays none of its clips (it holds the last one until its next task),
        -- or it is let go of.
        local giveUpAt = endAt + RELEASE_MAX_MS
        while Clock.now() < giveUpAt do
            ped = still()
            if not ped or not DoesEntityExist(ped) then break end
            local playing = false
            for _, c in ipairs(e.clips) do
                if IsEntityPlayingAnim(ped, e.dict, c.clip, 3) then playing = true break end
            end
            if not playing and Clock.now() >= endAt then break end
            Wait(500)
        end
        RemoveAnimDict(e.dict)
    end)
    return look
end
