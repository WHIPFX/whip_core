-- whip_core vehicle tests (plain Lua 5.4, no game): lua54 tests/vehicles/run.lua
--   Runs server/vehicles.lua and server/events_vehicles.lua in a stand-in game (tests/vehicles/harness.lua):
--     * after a start every car left out is put back once, a few at a time, one somebody waits for first;
--     * the position sweep reads every car once a round, a share at a time;
--     * a parking spot is blocked by the same cars whether the server has GetEntitiesInRadius or not;
--     * a walk over every vehicle reaches each once, the cars in the world first, and stops when told;
--     * cars left out past the limit go to their garages, the longest gone first, and only those nobody could want;
--     * a player at the street car cap gives up their oldest unused one.

local here = (arg[0]:gsub('[\\/][^\\/]*$', ''))
local H = assert(loadfile(here .. '/harness.lua'))(here .. '/../..')

local failures, passes = 0, 0
local function check(ok, what)
    if ok then passes = passes + 1 else failures = failures + 1; print('    FAIL ' .. what) end
end
local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end
local function row(id, more)
    local r = { vehicleId = id, ownerCharId = id, model = 'sultan', plate = 'P' .. id, state = 'out', garage = 'legion',
                x = id * 50.0, y = 0.0, z = 0.0, heading = 0.0, vehType = 'automobile', locked = false }
    for k, v in pairs(more or {}) do r[k] = v end
    return r
end

-- ---- put back after a start ----

local rows = {}
for i = 1, 60 do rows[i] = row(i, i > 50 and { state = 'garaged' } or i == 7 and { locked = true } or nil) end
H.query = function(sql) return sql:find('SELECT * FROM `vehicles`', 1, true) and rows or {} end
Vehicles.hasKeyInIgnition = function() Wait(H.dbMs); return true end
Vehicles.setLocked = function(id, locked) Wait(H.dbMs); Vehicles._records[id].locked = locked; return true end
local spawned = {}
Vehicles.onLife('spawned', function(e) spawned[#spawned + 1] = e.vehicleId end)

H.call(Vehicles.loadAll)
H.run(1100)                                  -- (it starts a second in)
local askedAt, answered = #spawned, false
CreateThread(function() Vehicles.awaitRestored(49, 8000); answered = Vehicles.getEntity(49) ~= nil end)
H.run(5000)
local placeOf49
for i, id in ipairs(spawned) do if id == 49 then placeOf49 = i end end
local once = {}
for _, id in ipairs(spawned) do once[id] = (once[id] or 0) + 1 end
local each = true
for i = 1, 50 do each = each and once[i] == 1 end
check(each and #spawned == 50, ('each car left out is put back once (%d)'):format(#spawned))
check(count(H.cars) == 50, 'and there is one of each in the world')
check(H.mostWriting == 5, ('five are written at once (%s)'):format(tostring(H.mostWriting)))
check(answered and askedAt < 35 and placeOf49 <= askedAt + 10,
    ('a car somebody waits for goes next (asked after %d, back as number %s)'):format(askedAt, tostring(placeOf49)))
check(Vehicles._records[7].locked == false, 'a locked car with its key inside is unlocked')

-- ---- the position sweep ----

for turn = 1, 10 do
    local before = count(H.damage)
    H.timers['vehicle position sweep']()
    if turn == 1 then check(count(H.damage) - before == 5, 'a turn reads a tenth of the cars') end
end
each = count(H.damage) == 50
for _, n in pairs(H.damage) do each = each and n == 1 end
check(each, 'ten turns read every car once')
check(H.every['vehicle position sweep']() == 3000, 'a turn every 3 s at 30 s')

-- ---- a parking spot ----

math.randomseed(7)
local same, blockedOnce = true, 0
for _ = 1, 400 do
    H.cars = {}
    for _ = 1, 12 do
        H.car(math.random() * 16 - 8, math.random() * 16 - 8, math.random() * 6 - 3, math.random() * 360,
            { bucket = math.random(8) == 1 and 3 or 0 })
    end
    for _, opts in ipairs({ { heading = math.random() * 360 }, {}, { radius = 6.0 } }) do
        rawset(_G, 'GetEntitiesInRadius', nil)
        local all = Vehicles.spotBlocked(0.0, 0.0, 0.0, opts)
        rawset(_G, 'GetEntitiesInRadius', H.nearNative)
        local near = Vehicles.spotBlocked(0.0, 0.0, 0.0, opts)
        if all then blockedOnce = blockedOnce + 1 end
        same = same and all == near
    end
end
check(same and blockedOnce > 100 and blockedOnce < 1200, ('near cars alone give the same answer (%d of 1200 blocked)'):format(blockedOnce))
H.cars = {}
for i = 1, 2000 do H.car(i * 30.0, 500.0, 0.0) end
H.natives = 0; Vehicles.spotBlocked(0.0, 0.0, 0.0, { heading = 0.0 }); local with = H.natives
rawset(_G, 'GetEntitiesInRadius', nil)
H.natives = 0; Vehicles.spotBlocked(0.0, 0.0, 0.0, { heading = 0.0 }); local without = H.natives
rawset(_G, 'GetEntitiesInRadius', H.nearNative)
print(('  a clear bay with 2,000 cars out: %d natives, was %d'):format(with, without))
check(with < 5, 'a clear bay reads no car far from it')

-- ---- a world of our own from here ----

local function world()
    H.cars, H.players, Vehicles._records, Vehicles._entities, Vehicles._byEntity = {}, {}, {}, {}, {}
    Vehicles._fingerprint, Vehicles._transitionLocks, Vehicles.invCache = {}, {}, {}
    for k in pairs(PlayersByCharId) do PlayersByCharId[k] = nil end
    for k in pairs(LoadingCharIds) do LoadingCharIds[k] = nil end
end
local function out(id, more)
    local def = row(id, more)
    Vehicles._records[id] = def
    local e = H.car(def.x, def.y, def.z)
    Vehicles._entities[id], Vehicles._byEntity[e] = e, id
    Vehicles._fingerprint[id] = { netId = e, model = 'sultan' }
    return e
end

-- ---- a walk over every vehicle ----

world()
for i = 1, 1000 do if i % 10 == 0 then out(i) else Vehicles._records[i] = row(i, { state = 'garaged' }) end end
local seen, t0 = {}, H.now
H.call(function()
    Vehicles.walkAll(function(id)
        seen[#seen + 1] = id
        if #seen == 150 then Vehicles._records[1] = nil; Vehicles._records[5000] = row(5000) end
    end)
end)
local uniq, first = {}, true
for i, id in ipairs(seen) do uniq[id] = true; if i <= 100 then first = first and id % 10 == 0 end end
check(count(uniq) == #seen and #seen >= 999, ('every vehicle once (%d)'):format(#seen))
check(first, 'the cars in the world first')
check(H.now - t0 >= 50, 'over several ticks')
local n = 0
H.call(function() Vehicles.walkAll(function() n = n + 1; return n < 3 end) end)
check(n == 3, 'and it stops when told')

-- ---- cars left out by players who are gone ----

--- The database's answer: every car out, its owner's car id the order they left in.
H.query = function(sql)
    if not sql:find('lastPlayed', 1, true) then return {} end
    local ids = {}
    for id, def in pairs(Vehicles._records) do if def.state == 'out' and not def.session then ids[#ids + 1] = { vehicleId = id } end end
    table.sort(ids, function(a, b) return a.vehicleId < b.vehicleId end)
    return ids
end
local function stateOf(ids) local s = {} for i, id in ipairs(ids) do s[i] = Vehicles._records[id].state end return table.concat(s, ' ') end

world()
Config.VehiclesLeftOutLimit = 10
for i = 1, 20 do out(i) end
check(H.call(Vehicles.putAwayLeftOut) == 0, 'nothing within ten minutes of a start')
H.now = H.now + 11 * 60000
H.player(1, 1, -5000.0, 0.0)                    -- 1: its owner is playing
LoadingCharIds[2] = 9                           -- 2: loading
Vehicles._records[3].ownerCharId = nil          -- 3: nobody's
Vehicles._records[4].reservation = 'impound'    -- 4: in custody
H.player(2, nil, 5 * 50.0, 60.0)                -- 5 and 6: somebody near
Vehicles._transitionLocks[8] = true             -- 8: busy
check(H.call(Vehicles.putAwayLeftOut) == 6, 'the 6 past the limit go')
check(stateOf({ 1, 2, 3, 4, 5, 6, 8 }) == 'out out out out out out out', 'none that somebody could want')
check(stateOf({ 7, 9, 10, 11, 12, 13 }) == 'garaged garaged garaged garaged garaged garaged', 'the longest gone')
check(stateOf({ 14, 20 }) == 'out out', 'and no more than that')
check(Vehicles.getEntity(9) == nil and Vehicles._records[9].x == nil, 'put away as Store does it')
check(H.call(Vehicles.putAwayLeftOut) == 0, 'at the limit nothing goes')

world()
for i = 1, 100 do out(i) end
check(H.call(Vehicles.putAwayLeftOut) == 20, 'twenty a pass')
-- Somebody who drives up to a car while the ones before it are put away keeps it
world()
for i = 1, 30 do out(i) end
H.player(1, 1, -5000.0, 0.0)
CreateThread(function() Wait(150); H.players[1].at = vector3(15 * 50.0, 0.0, 0.0) end)
H.call(Vehicles.putAwayLeftOut)
check(stateOf({ 14, 15, 16 }) == 'out out out' and stateOf({ 2, 3 }) == 'garaged garaged', 'a car somebody has just driven up to stays')

-- Cars nobody may put away are looked at over several ticks
world()
for i = 1, 500 do out(i) end
H.player(1, 1, 0.0, 0.0)
for i = 1, 500 do Vehicles._records[i].x = 0.0; H.cars[Vehicles._entities[i]].at = vector3(0.0, 0.0, 0.0) end
t0 = H.now
check(H.call(Vehicles.putAwayLeftOut) == 0 and H.now - t0 >= 80, ('500 cars with somebody near take several ticks (%d ms)'):format(H.now - t0))

Config.VehiclesLeftOutLimit = 0
check(H.call(Vehicles.putAwayLeftOut) == 0, '0 is no limit')

-- ---- the street car cap ----

local function street(id, holder, x, more)
    out(id, { session = true, x = x, ownerCharId = 0 })
    Vehicles._records[id].adoptedBy = holder
    for k, v in pairs(more or {}) do Vehicles._records[id][k] = v end
    Vehicles.invCache[id] = { trunk = {}, glovebox = {}, key = {} }
end
world()
local S = 1000000000
H.player(1, 1, 0.0, 0.0)
for i = 1, 19 do street(S + i, 1, i * 1000.0) end
street(S + 30, 2, 90000.0)
check(H.call(function() return Vehicles.mayAdoptStreetCar(1) end) and count(Vehicles._records) == 20, 'under the cap nothing goes')
street(S + 20, 1, 20.0)
Vehicles.invCache[S + 1].trunk[1] = { item = 'bread', amount = 1 }
H.player(2, 2, 2050.0, 0.0)
check(H.call(function() return Vehicles.mayAdoptStreetCar(1) end), 'at the cap there is room for one more')
check(Vehicles._records[S + 1] and Vehicles._records[S + 2] and not Vehicles._records[S + 3] and count(Vehicles._records) == 20,
    'the oldest goes, but not one with something in it or somebody near')
street(S + 21, 1, 22.0)
for id in pairs(Vehicles._records) do Vehicles.invCache[id].glovebox[2] = { item = 'bread', amount = 1 } end
check(not H.call(function() return Vehicles.mayAdoptStreetCar(1) end), 'all in use: refused, as before')

print(('%d passed, %d failed'):format(passes, failures))
os.exit(failures == 0 and 0 or 1)
