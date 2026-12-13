-- ============================================
-- A point placed in the world: PlacePoint
-- ============================================
--
-- For a position too far to find on a map: a see-through ghost (a small marker, a ped for where someone stands, or a
-- prop with others fixed to it, for something made of several) appears where the camera looks, and the object
-- viewer's Move takes over (tools/ov_move.lua): drag the centre dot over the world, the arrows along X / Y / Z, the
-- ring to turn it (R). Place (the bar's button, A on a pad) takes it; Esc (B) leaves it. The ghost is this game's alone
-- and goes when it is done.
--
-- FLYING (`fly`): a free camera (FreeCam, the furnisher's) instead of the player's own, as noclip. With the mouse, the
-- cursor drags the markers and the right button held flies (WASD) and looks; on a pad the sticks fly, X brings the
-- ghost to where the camera looks, the D-pad turns it (left, right) and raises or lowers it (up, down). The player
-- stays where they stood, hidden, and is back there after.
--
-- The settings page offers it as Place (tools/place_point.lua). OvMove is a tool's (tools/ov_move.lua, loaded after
-- this file) and FreeCam a later file's (client/freecam.lua): both asked only when a point is placed.

local GHOSTS = { 'prop_mp_placement_sm', 'prop_mp_cone_02', 'prop_roadcone02a' }   -- the first this game has
local REACH = 30.0
local FLY_REACH = 120.0    -- how far X looks for a surface from a flying camera
local LOAD_MS = 5000
local PAD_TURN = 90.0      -- degrees a second, D-pad left / right while flying
local PAD_LIFT = 1.0       -- metres a second, D-pad up / down while flying
local placing = false

--- Where the camera looks: the first surface within `reach`, else two metres in front of the player.
local function lookedAt(reach)
    local c, r = GetFinalRenderedCamCoord(), GetFinalRenderedCamRot(2)
    local px, rz = math.rad(r.x), math.rad(r.z)
    local dx, dy, dz = -math.sin(rz) * math.cos(px), math.cos(rz) * math.cos(px), math.sin(px)
    local ray = StartShapeTestRay(c.x, c.y, c.z, c.x + dx * reach, c.y + dy * reach, c.z + dz * reach, 1 + 16, PlayerPedId(), 0)
    local _, hit, at = GetShapeTestResult(ray)
    if hit == 1 or hit == true then return at, true end
    return GetOffsetFromEntityInWorldCoords(PlayerPedId(), 0.0, 2.0, 0.0), false
end

--- The props fixed to the ghost (`parts`: { { model, x, y, z, h }, ... } in its own space), made see-through like it.
--- One that is not on this server is left out.
---@async
---@return integer[] made
local function attachParts(ghost, parts)
    local made = {}
    for _, p in ipairs(type(parts) == 'table' and parts or {}) do
        local hash = type(p) == 'table' and type(p.model) == 'string' and LoadModel(p.model, LOAD_MS) or nil
        if hash then
            local o = CreateObjectNoOffset(hash, 0.0, 0.0, 0.0, false, false, false)
            SetModelAsNoLongerNeeded(hash)
            if o and o ~= 0 then
                SetEntityCollision(o, false, false)
                AttachEntityToEntity(o, ghost, 0, tonumber(p.x) or 0.0, tonumber(p.y) or 0.0, tonumber(p.z) or 0.0,
                    0.0, 0.0, tonumber(p.h) or 0.0, false, false, false, false, 2, true)
                SetEntityAlpha(o, 170, false)
                made[#made + 1] = o
            end
        end
    end
    return made
end

--- A flying camera's pad, each frame: X brings the ghost to where the camera looks, the D-pad turns and lifts it.
local function padFly(ghost, mn)
    if WhipKeyPressed(nil, 203) then
        local p, onSurface = lookedAt(FLY_REACH)
        if onSurface then SetEntityCoordsNoOffset(ghost, p.x, p.y, p.z - (mn and mn.z or 0.0), false, false, false) end
    end
    local dt = GetFrameTime()
    local turn = (WhipKeyHeld(nil, 190) and 1 or 0) - (WhipKeyHeld(nil, 189) and 1 or 0)
    local lift = (WhipKeyHeld(nil, 188) and 1 or 0) - (WhipKeyHeld(nil, 187) and 1 or 0)
    if turn ~= 0 then SetEntityHeading(ghost, (GetEntityHeading(ghost) - turn * PAD_TURN * dt) % 360.0) end
    if lift ~= 0 then
        local p = GetEntityCoords(ghost)
        SetEntityCoordsNoOffset(ghost, p.x, p.y, p.z + lift * PAD_LIFT * dt, false, false, false)
    end
end

--- Place a point in the world. Waits until Place or Esc.
---@param opts table|nil { at = { x, y, z, w? } (the point as it is: its heading is kept), model = a prop or ped name,
---                       ped = true (the model is a ped: it stands, and turns), parts = { { model, x, y, z, h } } (props
---                       fixed to a prop ghost, in its space), fly = true (a free camera, as noclip), label = the bar's
---                       name }
---@return table|false point  { x, y, z, w } (w: its heading), or false
---@return string|nil why  'cancelled', 'busy', 'model'
function PlacePoint(opts)
    opts = type(opts) == 'table' and opts or {}
    if placing or OvMove.active() or (opts.fly == true and FreeCam.isActive()) then return false, 'busy' end
    placing = true
    local hash
    for _, name in ipairs(type(opts.model) == 'string' and { opts.model } or GHOSTS) do
        hash = LoadModel(name, LOAD_MS)
        if hash then break end
    end
    if not hash then placing = false return false, 'model' end
    local ped = opts.ped == true and IsModelAPed(hash)
    local fly = opts.fly == true and not ped

    -- Where it starts: always where the camera looks, standing on that surface (the point as it is may be across
    -- the map). Its heading is the point's, else facing the player, as one standing at a counter would.
    local p, onSurface = lookedAt(REACH)
    local mn = GetModelDimensions(hash)
    local x, y, z = p.x, p.y, p.z - (onSurface and mn and mn.z or 0.0)
    local at = opts.at
    local h = type(at) == 'table' and tonumber(at.w) or (GetEntityHeading(PlayerPedId()) + 180.0) % 360.0

    local ghost
    if ped then
        ghost = CreatePed(4, hash, x, y, z, h, false, false)
        SetBlockingOfNonTemporaryEvents(ghost, true)
        SetEntityInvincible(ghost, true)
    else
        ghost = CreateObjectNoOffset(hash, x, y, z, false, false, false)
        SetEntityHeading(ghost, h)
    end
    SetModelAsNoLongerNeeded(hash)
    SetEntityCollision(ghost, false, false)
    FreezeEntityPosition(ghost, true)
    SetEntityAlpha(ghost, 170, false)
    local parts = ped and {} or attachParts(ghost, opts.parts)
    local function clear()
        for _, o in ipairs(parts) do
            if DoesEntityExist(o) then DeleteEntity(o) end
        end
        if DoesEntityExist(ghost) then DeleteEntity(ghost) end
    end

    -- The free camera starts where the player's was, looking the same way; it listens to the mouse only while the
    -- right button is down (Move's look, below), as the furnisher's does.
    local lookingMouse = false
    if fly then
        FreeCam.start({ pedFollows = false, pad = 'auto', coords = GetFinalRenderedCamCoord(), rot = GetFinalRenderedCamRot(2) })
        FreeCam.setInputEnabled(false)
    end

    local result, finished = nil, false
    -- Place: the bar's button, or A on a pad (Move reads only B there, which leaves it)
    local function take()
        local q = GetEntityCoords(ghost)
        result = { x = q.x, y = q.y, z = q.z, w = GetEntityHeading(ghost) }
        OvMove.stop()
    end
    local ok, why = OvMove.start({
        entity = ghost, kind = ped and 'npc' or 'object', tilt = false,
        name = type(opts.label) == 'string' and opts.label or 'Point',
        caption = 'Placing', doneText = 'Place', onDone = take,
        -- Flying: the right button flies this camera, and the pad is this file's (padFly), its hints with it.
        onLook = fly and function(on) lookingMouse = on end or nil,
        padMove = not fly,
        -- The keyboard's (pad = false): the pad has its own, padKeys.
        keys = fly and {
            { key = 'Right mouse', text = 'fly (WASD) and look', pad = false }, { key = 'R', text = 'rotate', pad = false },
            { key = 'Shift', text = 'snap', pad = false }, { key = 'Esc', text = 'cancel', pad = false },
        } or nil,
        padKeys = fly and {
            { pads = { 'ls', 'rs' }, text = 'fly' }, { pad = 'x', text = 'bring it here' },
            { pad = 'dpad', text = 'turn, raise, lower' }, { pad = 'a', text = 'place' }, { pad = 'b', text = 'cancel' },
        } or nil,
    }, function() finished = true end)
    if not ok then
        clear()
        if fly then FreeCam.stop({ movePed = false }) end
        placing = false
        return false, why
    end
    while not finished do
        if WhipKeyPressed(nil, 201) then take() end
        if fly and not finished then
            local pad = WhipLastInputIsPad()
            FreeCam.setInputEnabled(pad or lookingMouse)
            if pad then padFly(ghost, mn) end
        end
        Wait(0)
    end
    clear()
    if fly then FreeCam.stop({ movePed = false }) end
    placing = false
    if not result then return false, 'cancelled' end
    return result
end

exports('PlacePoint', PlacePoint)

AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then placing = false end
end)
