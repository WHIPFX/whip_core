-- ============================================
-- THE AIM DOT: whip's crosshair, for any weapon
-- ============================================
--
-- While the player aims, GTA's reticle gives way to a dot (Config.AimDot). It sits where the weapon points: the
-- middle of the screen, or, with the muzzle up against something the camera sees past, on that, in red. A melee
-- weapon and the petrol can get none; a thrown weapon (give mode's ball too) gets the middle, as it arcs.
--
-- Something aimed that is not a weapon in the hand holds the dot up while it aims (the AimDot export).
--
-- CROSSHAIRS. Other resources can ship their own. RegisterCrosshair names one and sets out its parts (rings, arcs,
-- ticks, a dot) round the aim point; the parts stand out from it by a SPREAD, an angle: a shot that strays that far
-- off the aim line lands on them. While a resource asks for one (UseCrosshair), a gun in the hand is aimed with it in
-- place of the dot, opened to the spread it says (SetCrosshairSpread), and turned red against a wall as the dot is.
-- The last resource to ask is the one shown; letting go (UseCrosshair(false)) or stopping brings back the one before,
-- or the dot. Thrown weapons and AimDot holds keep the dot.
--
--   exports.whip_core:RegisterCrosshair('mygun_ring', { parts = { { kind = 'ring' } } })
--   exports.whip_core:UseCrosshair('mygun_ring')     -- while your gun is drawn
--   exports.whip_core:SetCrosshairSpread(1.5)        -- degrees, as it changes
--   exports.whip_core:UseCrosshair(false)            -- put away

local NO_DOT = {
    [GetHashKey('GROUP_UNARMED') & 0xFFFFFFFF]   = true,
    [GetHashKey('GROUP_MELEE') & 0xFFFFFFFF]     = true,
    [GetHashKey('GROUP_PETROLCAN') & 0xFFFFFFFF] = true,
}
local MIDDLE = { [GetHashKey('GROUP_THROWN') & 0xFFFFFFFF] = true }

local RAY_FLAGS  = 1 + 2 + 8   -- the map, vehicles, objects
local RAY_LENGTH = 3.0         -- how far past the muzzle something counts
local NEAR_MUZZLE = 1.5        -- a hit closer than this is checked against what the camera sees
local RAY_EVERY  = 3           -- frames between rays; the dot holds still in between
local IDLE_MS    = 250         -- nothing that aims in the hand: looked at this often
local MAX_SPREAD = 30          -- degrees: the widest a crosshair opens
local MAX_PARTS  = 16

local holds = {}               -- [resource] = true while it aims something with no weapon of its own
local shown = nil              -- what the page shows: { x, y, blocked, cross, r }, nil when hidden
local gunEntity, muzzleBone = nil, -1
local frame = 0
local running = false

local function enabled() return Config.AimDot ~= false end

-- ---- Crosshairs ----

local PART_KINDS = { ring = true, arc = true, tick = true, dot = true }

local function num(v, lo, hi, default)
    v = tonumber(v)
    if not v or v ~= v then return default end
    return math.max(lo, math.min(hi, v))
end

--- A crosshair as the page draws it, from what a resource sent: every part checked, nothing else kept.
---@return table|nil clean
---@return string|nil why
local function cleanCrosshair(def)
    if type(def) ~= 'table' or type(def.parts) ~= 'table' then
        return nil, 'a crosshair is { parts = { { kind = \'ring\' }, ... } }'
    end
    local parts = {}
    for i, p in ipairs(def.parts) do
        if i > MAX_PARTS then return nil, ('a crosshair has at most %d parts'):format(MAX_PARTS) end
        if type(p) ~= 'table' or not PART_KINDS[p.kind] then
            return nil, ('part %d: its kind is ring, arc, tick or dot'):format(i)
        end
        local part = { kind = p.kind }
        if p.kind == 'arc' then
            part.from, part.to = num(p.from, -360, 360, 0), num(p.to, -360, 720, 90)
            if part.to <= part.from then return nil, ('part %d: an arc runs from `from` to a larger `to`'):format(i) end
        elseif p.kind == 'tick' then
            part.at, part.length = num(p.at, -360, 360, 0), num(p.length, 1, 200, 10)
        elseif p.kind == 'dot' then
            part.size = num(p.size, 1, 40, 4)
        end
        parts[i] = part
    end
    if #parts == 0 then return nil, 'a crosshair needs at least one part' end
    return { parts = parts, min = num(def.min, 0, 200, 6), width = num(def.width, 1, 12, 2) }
end

local crosshairs = Registry.new('crosshair', {
    label = 'crosshair',
    validate = function(id, def)
        if type(id) ~= 'string' or #id > 64 or not id:match('^[%w_%-%.:]+$') then
            return false, 'a crosshair\'s name is letters, digits and _ - . : (at most 64)'
        end
        local _, why = cleanCrosshair(def)
        if why then return false, ('crosshair "%s": %s'):format(id, why) end
        return true
    end,
})

local uses = {}                -- [resource] = { name, spread, order }: the crosshair it asks for; the newest is shown
local useOrder = 0

--- The crosshair to draw now, and its spread: the newest ask whose crosshair is still registered.
---@return string|nil name
---@return number spread
local function activeUse()
    local best = nil
    for _, use in pairs(uses) do
        if crosshairs:get(use.name) ~= nil and (not best or use.order > best.order) then best = use end
    end
    if not best then return nil, 0 end
    return best.name, best.spread
end

--- A spread, in degrees, as a share of the screen's height at the camera's field of view now.
local function spreadToScreen(spread)
    if spread <= 0 then return 0 end
    local fov = GetFinalRenderedCamFov()
    if not fov or fov <= 1 then fov = 50 end
    return math.tan(math.rad(spread)) / math.tan(math.rad(fov / 2)) / 2
end

-- ---- The dot ----

local sentDefs = {}            -- [name] = the registered table last sent to the page

--- 'muzzle', 'middle', or nil for a weapon that gets no dot.
local function dotKind(ped)
    local group = GetWeapontypeGroup(GetSelectedPedWeapon(ped)) & 0xFFFFFFFF
    if NO_DOT[group] then return nil end
    return MIDDLE[group] and 'middle' or 'muzzle'
end

local function show(x, y, blocked, cross, r)
    r = math.floor((r or 0) * 2000 + 0.5) / 2000   -- about 0.7 px at 1440p: no message for less
    if shown and shown.x == x and shown.y == y and shown.blocked == blocked and shown.cross == cross and shown.r == r then
        return
    end
    shown = { x = x, y = y, blocked = blocked, cross = cross, r = r }
    -- A crosshair's parts go with it the first time, and again only once its owner registers it differently.
    local def = cross and crosshairs:get(cross) or nil
    local send = nil
    if def ~= nil and sentDefs[cross] ~= def then
        sentDefs[cross] = def
        send = cleanCrosshair(def)
    end
    SendNUIMessage({ action = 'aimDot', on = true, x = x, y = y, blocked = blocked, cross = cross, r = r, def = send })
end

local function hide()
    if not shown then return end
    shown = nil
    SendNUIMessage({ action = 'aimDot', on = false })
end

--- Where the gun points: the middle, or the spot on a wall right in front of the muzzle that the camera sees past.
local function muzzlePoint(ped)
    ---@diagnostic disable-next-line: redundant-parameter -- p1, NativeDB's 2nd: not in the natives' docs
    local gun = GetCurrentPedWeaponEntityIndex(ped, 0)
    if not gun or gun == 0 then return 0.5, 0.5, false end
    if gun ~= gunEntity then
        gunEntity = gun
        local bone = GetEntityBoneIndexByName(gun, 'gun_muzzle')
        muzzleBone = bone ~= -1 and bone or 7
    end

    local camPos, camRot = GetGameplayCamCoord(), GetGameplayCamRot(2)
    local rz, rx = math.rad(camRot.z), math.rad(camRot.x)
    local cx = math.abs(math.cos(rx))
    local dir = vector3(-math.sin(rz) * cx, math.cos(rz) * cx, math.sin(rx))

    local muzzle = GetWorldPositionOfEntityBone(gun, muzzleBone)
    local to = muzzle + dir * RAY_LENGTH
    local _, hit, at = GetShapeTestResult(StartShapeTestRay(muzzle.x, muzzle.y, muzzle.z, to.x, to.y, to.z, RAY_FLAGS, ped, 0))
    if hit ~= 1 then return 0.5, 0.5, false end
    local near = #(muzzle - at)
    if near >= NEAR_MUZZLE then return 0.5, 0.5, false end

    local camTo = camPos + dir * RAY_LENGTH
    local _, camHit, camAt = GetShapeTestResult(StartShapeTestRay(camPos.x, camPos.y, camPos.z, camTo.x, camTo.y, camTo.z, RAY_FLAGS, ped, 0))
    local camFar = camHit == 1 and #(camPos - camAt) or RAY_LENGTH
    if near >= camFar - 0.3 then return 0.5, 0.5, false end

    local onScreen, sx, sy = GetScreenCoordFromWorldCoord(at.x, at.y, at.z)
    if not onScreen then return 0.5, 0.5, true end
    return sx, sy, true
end

local function loop()
    if running then return end
    running = true
    CreateThread(function()
        local player = PlayerId()
        local mx, my, mb = 0.5, 0.5, false   -- the muzzle's point from the last ray
        while enabled() do
            local ped = PlayerPedId()
            local kind = dotKind(ped)
            local held = next(holds) ~= nil
            local aiming = held or (kind ~= nil and IsPlayerFreeAiming(player))
            if not aiming then
                hide()
                frame = 0
                Wait(kind and 0 or IDLE_MS)
            else
                HideHudComponentThisFrame(14)   -- GTA's reticle
                if kind == 'muzzle' then
                    frame = frame + 1
                    if not shown or frame >= RAY_EVERY then
                        frame = 0
                        mx, my, mb = muzzlePoint(ped)
                    end
                    local cross, spread = activeUse()
                    show(mx, my, mb, cross, cross and spreadToScreen(spread) or 0)
                else
                    show(0.5, 0.5, false)
                end
                Wait(0)
            end
        end
        hide()
        gunEntity = nil
        running = false
    end)
end

--- Hold the dot up while a resource aims something that is not a weapon in the hand; false lets go.
exports('AimDot', function(on)
    holds[GetInvokingResource() or GetCurrentResourceName()] = on == true or nil
    if next(holds) then loop() end
end)

--- Name a crosshair: { parts = { ... }, min?, width? }. Its owner changes it by registering it again.
exports('RegisterCrosshair', function(name, def)
    local owner = Registry.caller()
    return crosshairs:add(owner, name, def)
end)

exports('RemoveCrosshair', function(name)
    local owner = Registry.caller()
    return crosshairs:remove(owner, name)
end)

--- Aim guns with this crosshair (anyone's, by name) while you ask; false lets go. A new one starts closed.
exports('UseCrosshair', function(name)
    local owner = Registry.caller()
    if name == false or name == nil then
        uses[owner] = nil
        return true
    end
    if type(name) ~= 'string' or crosshairs:get(name) == nil then
        return false, ('no crosshair "%s" is registered'):format(tostring(name))
    end
    local use = uses[owner]
    if use and use.name == name then return true end
    useOrder = useOrder + 1
    uses[owner] = { name = name, spread = 0, order = useOrder }
    return true
end)

--- How far your crosshair is open: degrees off the aim line, 0 to 30. Call it as it changes.
exports('SetCrosshairSpread', function(degrees)
    local use = uses[Registry.caller()]
    if use then use.spread = num(degrees, 0, MAX_SPREAD, 0) end
end)

AddEventHandler('onResourceStop', function(res)
    holds[res] = nil
    uses[res] = nil
end)

Settings.onChange('AimDot', function() if enabled() then loop() end end)
loop()
