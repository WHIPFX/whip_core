-- ============================================
-- Player Uses Animated Prop, the player's side
-- ============================================
--
-- The card (server/director/nodes_props.lua) names this player. Their game walks them onto the animated prop's spot
-- with only the camera, chat and the pause menu working (client/anim_prop_actor.lua's walk), and tells the server when
-- they are there; the server names the beat's moment and their game plays it (the actor's play). It ends when the
-- server says, and by itself with a death, a logout or when the time it was given is up: nothing the server fails to
-- say can leave a player held. The prop's side, on every game, is client/anim_props.lua.

local CONTROLS = { 0, 1, 2, 3, 4, 5, 6, 26, 79, 80, 199, 200, 245, 249 }   -- look, chat, pause (as Ride along's)
local LOOK_MS  = 100

local use = nil   -- { token, untilAt, anim (once it plays) }

--- The beat's clips stopped on the player (a scene's last one is held until something stops it). A scenario ends
--- itself (client/anim_prop_actor.lua).
local function stopClips(anim)
    local e = anim and DirectorAnimProps.get(anim)
    if not e or type(e.clips) ~= 'table' then return end
    local ped = PlayerPedId()
    for _, c in ipairs(e.clips) do
        local dict = type(c.dict) == 'string' and c.dict or e.dict
        if type(dict) == 'string' and type(c.clip) == 'string' and IsEntityPlayingAnim(ped, dict, c.clip, 3) then
            StopAnimTask(ped, dict, c.clip, 2.0)
        end
    end
end

--- Their controls back: the one way out (the server's word, a death, a logout, the time up). Safe twice.
local function over()
    if not use then return end
    local anim = use.anim
    use = nil
    ControlBlocks.release('animPropUse')
    stopClips(anim)
end

local function tell(token, how) TriggerServerEvent('whip_core:server:animPropUse', token, how) end

--- `walk`: { at, pre, pace, lineUpMs }. `maxMs`: from now, when this lets go by itself.
RegisterNetEvent('whip_core:client:animPropUse', function(token, walk, maxMs)
    if type(token) ~= 'number' or type(walk) ~= 'table' or type(walk.at) ~= 'table' then return end
    over()
    if PlayerIsDead or not PlayerLoaded then
        tell(token, 'failed')
        return
    end
    local u = { token = token, untilAt = GetGameTimer() + (tonumber(maxMs) or 0) }
    use = u
    ControlBlocks.hold('animPropUse', { all = true, except = CONTROLS })
    local function still()
        if use ~= u or PlayerIsDead then return nil end
        return PlayerPedId()
    end
    local look = AnimPropActor.walk(PlayerPedId(), walk, (tonumber(walk.lineUpMs) or 15000) + 3000, still)
    CreateThread(function()
        while use == u do
            if look.check() == 'done' then
                tell(token, 'there')
                break
            end
            Wait(LOOK_MS)
        end
        -- Held until the server says, or by itself once its time is up.
        while use == u do
            if GetGameTimer() >= u.untilAt then over() break end
            Wait(250)
        end
    end)
end)

--- `play`: { anim, at, scene, startAt }: the beat, from the server's moment.
RegisterNetEvent('whip_core:client:animPropPlay', function(token, play)
    local u = use
    if not u or u.token ~= token or type(play) ~= 'table' then return end
    u.anim = type(play.anim) == 'string' and play.anim or nil
    local look = AnimPropActor.play(PlayerPedId(), play, function()
        if use ~= u or PlayerIsDead then return nil end
        return PlayerPedId()
    end)
    if look.failed then tell(token, 'failed') end
end)

RegisterNetEvent('whip_core:client:animPropOver', function(token)
    if use and use.token == token then over() end
end)

--- A death or a logout: let go, and say so (the card ends Could not).
local function abandon()
    if not use then return end
    local token = use.token
    over()
    tell(token, 'failed')
end
AddEventHandler('whip_core:player:died', abandon)
AddEventHandler('whip_core:player:logout', abandon)

AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then ControlBlocks.release('animPropUse') end
end)
