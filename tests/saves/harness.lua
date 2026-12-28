-- The stand-in game for tests/saves/run.lua: whip_core's save files run as they are, on a clock and a database the
-- test drives. Whatever else they reach for answers nil when called.

local root = ...

local standin
standin = setmetatable({}, {
    __index = function(_, k) if type(k) == 'number' then return nil end return standin end,
    __call  = function() return nil end,
})
local ABSENT = { TestSeams = true, Actions = true, Director = true }
setmetatable(_G, { __index = function(_, k)
    if not ABSENT[k] and type(k) == 'string' and k:match('^[A-Z]') then return standin end
end })

local H = { now = 0, timers = {}, every = {}, life = {}, commits = {}, bad = {} }

exports = setmetatable({}, { __call = function() end, __index = function() return standin end })
json = { encode = function(v) return type(v) == 'table' and '{}' or tostring(v) end, decode = function() return {} end }
local vec = { __sub = function(a, b) return setmetatable({ x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }, getmetatable(a)) end,
              __len = function(a) return math.sqrt(a.x ^ 2 + a.y ^ 2 + a.z ^ 2) end }
function vector3(x, y, z) return setmetatable({ x = x, y = y, z = z }, vec) end
function GetGameTimer() return H.now end
function Every(name, ms, fn) H.timers[name], H.every[name] = fn, ms end
function CreateThread() end   -- the flush thread is not run: the tests call Stores.flushAll

ErrorTap = { caught = print, threadLike = function(_, f) return f end }
DbHealth = { up = true }
CoreStop, FinalSave = { add = function() end }, { add = function() end }
Players = {}
Stats = { getForSave = function() return { health = 200, armour = 50, statuses = { hunger = 40 } } end }
Vehicles = {
    onLife = function(name, fn) H.life[name] = H.life[name] or {}; table.insert(H.life[name], fn) end,
    getDef = function(id) return { vehicleId = id } end,
}
function H.vehicle(name, data) for _, fn in ipairs(H.life[name]) do fn(data) end end

Config = { FlushInterval = 1000, PlayerPositionSaveInterval = 30, PlayerPositionEpsilon = 2.0, VehicleStatsSaveInterval = 15,
    VehicleStats = {}, ContainerSlots = { player = 50, accessory = 10 }, Items = {}, AccessorySlots = {}, Weapons = {},
    VehicleStorage = {}, Containers = {}, RetiredItems = {}, FoodItems = {}, IgnitionKeys = {} }

--- A transaction: its statements kept in H.commits, H.during(n) run while it is out (what the server does meanwhile),
--- and refused when it carries a statement of H.bad.
MySQL = { transaction = { await = function(queries)
    local sent = {}
    for i, q in ipairs(queries) do sent[i] = q.query end
    H.commits[#H.commits + 1] = sent
    if H.during then H.during(#H.commits) end
    for _, q in ipairs(sent) do if H.bad[q] then return false end end
    return true
end } }

for _, file in ipairs({ 'shared/registry.lua', 'server/player.lua', 'server/stores.lua', 'server/vehicle_stats.lua' }) do
    assert(loadfile(root .. '/' .. file))()
end

return H
