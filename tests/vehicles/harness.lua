-- The stand-in game for tests/vehicles/run.lua: whip_core's vehicle files run as they are, on a clock, cars, players
-- and a database the test drives. Whatever else they reach for answers nil when called.

local root = ...

local standin
standin = setmetatable({}, {
    __index = function(_, k) if type(k) == 'number' then return nil end return standin end,
    __call  = function() return nil end,
})
local ABSENT = { TestSeams = true, Actions = true, Director = true, GetEntitiesInRadius = true, GetEntityOrphanMode = true }
setmetatable(_G, { __index = function(_, k)
    if not ABSENT[k] and type(k) == 'string' and k:match('^[A-Z]') then return standin end
end })

local H = { now = 0, timers = {}, every = {}, cars = {}, players = {}, rows = {}, natives = 0, dbMs = 20, threads = {} }

-- ---- threads, on H.now ----
function Wait(ms) coroutine.yield(ms or 0) end
function CreateThread(fn) H.threads[#H.threads + 1] = { co = coroutine.create(fn), at = H.now } end
Citizen = { CreateThread = CreateThread, CreateThreadNow = CreateThread, Wait = Wait }
function SetTimeout(ms, fn) H.threads[#H.threads + 1] = { co = coroutine.create(fn), at = H.now + ms } end
--- Run every thread for `ms`, a 10 ms tick at a time.
function H.run(ms)
    local untilT = H.now + ms
    while H.now < untilT do
        local due = H.threads
        H.threads = {}
        for _, t in ipairs(due) do
            if t.at > H.now then H.threads[#H.threads + 1] = t else
                local ok, wait = coroutine.resume(t.co)
                if not ok then error(debug.traceback(t.co, tostring(wait)), 0) end
                if coroutine.status(t.co) ~= 'dead' then
                    t.at = H.now + math.max(10, tonumber(wait) or 0)
                    H.threads[#H.threads + 1] = t
                end
            end
        end
        H.now = H.now + 10
    end
end
--- Run `fn` to its end in a thread; answers what it returned.
function H.call(fn)
    local out
    CreateThread(function() out = table.pack(fn()) end)
    for _ = 1, 100000 do if out then break end H.run(10) end
    return table.unpack(assert(out, 'the call never ended'), 1, out.n)
end

exports = setmetatable({}, { __call = function() end, __index = function() return standin end })
json = { encode = function() return '{}' end, decode = function() return {} end }
local vec = {}
vec.__index = vec
vec.__sub = function(a, b) return vector3(a.x - b.x, a.y - b.y, a.z - b.z) end
vec.__len = function(a) return math.sqrt(a.x ^ 2 + a.y ^ 2 + a.z ^ 2) end
function vector3(x, y, z) return setmetatable({ x = x, y = y, z = z }, vec) end
vector4 = vector3
function GetGameTimer() return H.now end
function GetCurrentResourceName() return 'whip_core' end
function GetHashKey(s) return s end
function AddEventHandler() end
function RegisterNetEvent() end
function Every(name, ms, fn) H.timers[name], H.every[name] = fn, ms end

-- ---- cars and players ----
local function native(fn) return function(...) H.natives = H.natives + 1; return fn(...) end end
local nextHandle = 1000
function H.car(x, y, z, heading, more)
    nextHandle = nextHandle + 1
    local c = { at = vector3(x, y, z or 0.0), heading = heading or 0.0, bucket = 0, model = 'sultan' }
    for k, v in pairs(more or {}) do c[k] = v end
    H.cars[nextHandle] = c
    return nextHandle
end
function H.player(src, charId, x, y)
    H.players[src] = { at = vector3(x, y, 0.0), bucket = 0 }
    if charId then PlayersByCharId[charId] = { source = src, charId = charId } end
end
local function entityOf(e) return H.cars[e] or H.players[e - 500000] end
DoesEntityExist = native(function(e) return entityOf(e) ~= nil end)
GetEntityCoords = native(function(e) return entityOf(e).at end)
GetEntityHeading = native(function(e) return entityOf(e).heading end)
GetEntityModel = native(function(e) return entityOf(e).model end)
GetEntityRoutingBucket = native(function(e) return entityOf(e).bucket end)
SetEntityRoutingBucket = native(function() end)
NetworkGetNetworkIdFromEntity = native(function(e) return e end)
DeleteEntity = native(function(e) H.cars[e] = nil end)
CreateVehicleServerSetter = native(function(_, _, x, y, z, h) return H.car(x, y, z, h) end)
GetVehicleType = native(function() return 'automobile' end)
GetVehiclePedIsIn = native(function(ped) return H.players[ped - 500000].inCar or 0 end)
GetPlayerPed = native(function(s) return H.players[tonumber(s)] and 500000 + tonumber(s) or 0 end)
GetPlayerRoutingBucket = native(function(s) return H.players[tonumber(s)].bucket end)
function GetPlayers()
    local out = {}
    for s in pairs(H.players) do out[#out + 1] = tostring(s) end
    return out
end
GetAllVehicles = native(function()
    local out = {}
    for e in pairs(H.cars) do out[#out + 1] = e end
    return out
end)
function H.nearNative(x, y, z, radius, kind)
    H.natives = H.natives + 1
    assert(kind == 2, 'vehicles only')
    local out, at = {}, vector3(x, y, z)
    for e, c in pairs(H.cars) do if #(c.at - at) < radius then out[#out + 1] = e end end
    return out
end

-- ---- the rest of whip_core ----
ErrorTap = { caught = print, threadLike = function(_, f) return f end }
DbHealth = { up = true }
CoreStop, FinalSave = { add = function() end }, { add = function() end }
Players, PlayersByCharId, LoadingCharIds = {}, {}, {}
H.damage = {}
VehicleDamage = { sweep = function(id) H.damage[id] = (H.damage[id] or 0) + 1 end, read = function() end }
Stores = setmetatable({ viewerCount = function() return 0 end, settle = function() return true end }, { __index = standin })
Registry = setmetatable({ alive = function() return true end }, { __index = standin })
Garages = setmetatable({ get = function(k) return k == 'legion' and { name = 'Legion' } or nil end }, { __index = standin })
function DbBool(v) return v == true or v == 1 end
Config = { VehiclePositionSaveInterval = 30, VehiclePositionEpsilon = 2.0, VehiclesLeftOutLimit = 200, GarageSpotRadius = 3.5,
    VehicleStats = {}, Items = {}, IgnitionKeys = {}, GaragePositionHelper = { length = 5.2, width = 2.6 } }
local function query(sql) Wait(H.dbMs); return H.query and H.query(sql) or {} end
MySQL = { query = { await = query }, update = { await = query }, transaction = { await = function() Wait(H.dbMs); return true end },
          insert = { await = query }, single = { await = query }, scalar = { await = query } }

for _, file in ipairs({ 'shared/statebags.lua', 'shared/garage_bay.lua', 'server/vehicles.lua', 'server/events_vehicles.lua' }) do
    assert(loadfile(root .. '/' .. file))()
end
H.threads = {}

-- Of whip's own that these tests are not about: a row written is a wait and the fields on the record
Vehicles.ensureTable = function() end
Vehicles.reconcileWorld = function() end
Vehicles.flushStorage = function() return true end
Vehicles.unloadIfIdle = function() return true end
Vehicles.missingModel = function() return nil end
Vehicles.getDefaultGarage = function() return 'legion' end
Vehicles.persist = function(id, fields)
    H.writing = (H.writing or 0) + 1
    H.mostWriting = math.max(H.mostWriting or 0, H.writing)
    Wait(H.dbMs)
    H.writing = H.writing - 1
    for k, v in pairs(fields) do Vehicles._records[id][k] = v ~= Vehicles.NULL and v or nil end
    return true
end

return H
