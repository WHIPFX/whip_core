-- whip_core save tests (plain Lua 5.4, no game): lua54 tests/saves/run.lua
--   Runs server/stores.lua, server/player.lua and server/vehicle_stats.lua in a stand-in game (tests/saves/harness.lua):
--     * a save pass writes in batches, never splits a group, keeps the activity log's order, writes a unit as it is
--       when its batch goes, and one bad row holds back only itself;
--     * a character's row and position are one UPDATE, and each clears only what it wrote;
--     * the position sweep takes every player once a round, a share at a time;
--     * a car's use rate is the product of its asks, whatever is added, replaced, dropped, moved or stopped.

local here = (arg[0]:gsub('[\\/][^\\/]*$', ''))
local H = assert(loadfile(here .. '/harness.lua'))(here .. '/../..')

local failures, passes = 0, 0
local function check(ok, what)
    if ok then passes = passes + 1 else failures = failures + 1; print('    FAIL ' .. what) end
end

-- ---- save passes ----

local values = {}        -- [key] = what the unit writes now
Stores.defineUnit('row', { persist = function(key)
    return { { query = key .. '=' .. tostring(values[key]), values = {} } }
end })
Stores.defineUnit('log', { writeOrder = function(key) return key end, persist = function(key)
    return { { query = 'log' .. key, values = {} } }
end })

local function reset()
    H.commits, H.during, H.bad = {}, nil, {}
    H.now = H.now + 1000000
    for _, set in ipairs({ '_dirty', '_quarantine', '_inflight', '_linked', '_groups', '_dirtySince' }) do Stores[set] = {} end
end
local function row(key, v) values[key] = v or 1; return Stores.unit('row', key) end
local function owe(n) for i = 1, n do Stores.markDirty(row('r' .. i)) end end
--- [statement] = the commits it was in, and the most statements any commit had
local function sent()
    local at, most = {}, 0
    for i, c in ipairs(H.commits) do
        most = math.max(most, #c)
        for _, q in ipairs(c) do at[q] = at[q] or {}; table.insert(at[q], i) end
    end
    return at, most
end

for _, opts in ipairs({ { background = true }, { force = true } }) do
    local how = opts.force and 'forced' or 'timer'
    reset(); owe(300)
    check(Stores.flushAll(opts) == true, how .. ': 300 rows answer true')
    local at, most = sent()
    local once = true
    for i = 1, 300 do local a = at['r' .. i .. '=1']; once = once and a ~= nil and #a == 1 end
    check(once and next(Stores._dirty) == nil, how .. ': each row is written once and owed no more')
    check(#H.commits == 12 and most == 25, ('%s: 12 transactions of 25 (%d of up to %d)'):format(how, #H.commits, most))
end

reset(); owe(25)
Stores.flushAll({ background = true })
check(#H.commits == 1, 'a small pass is one transaction')

-- Groups: 30 trades of two, 1 of 40
reset()
for i = 1, 30 do Stores.saveAll({ row('a' .. i), row('b' .. i) }) end
local big = {}
for i = 1, 40 do big[i] = row('g' .. i) end
Stores.saveAll(big)
check(Stores.flushAll({ background = true }) == true, 'groups: all land')
do
    local at, together = sent(), true
    for i = 1, 30 do together = together and at['a' .. i .. '=1'][1] == at['b' .. i .. '=1'][1] end
    for i = 2, 40 do together = together and at['g' .. i .. '=1'][1] == at['g1=1'][1] end
    check(together and #H.commits > 1, 'groups: never split, a group past the size included')
    check(next(Stores._linked) == nil and next(Stores._groups) == nil, 'groups: untied once written')
end

-- The activity log: 40 log units, some tied to rows, among 60 rows
reset(); owe(60)
for i = 40, 1, -1 do
    if i % 3 == 0 then Stores.saveAll({ Stores.unit('log', i), row('t' .. i) }) else Stores.markDirty(Stores.unit('log', i)) end
end
Stores.flushAll({ background = true })
do
    local order = {}
    for _, c in ipairs(H.commits) do for _, q in ipairs(c) do order[#order + 1] = tonumber(q:match('^log(%d+)$')) end end
    local sorted = #order == 40
    for i, n in ipairs(order) do sorted = sorted and n == i end
    check(sorted, 'log: every row in its order')
    check(sent()['log1'][1] == 1 and sent()['log40'][1] == 1, 'log: all in the first transaction')
end

-- One bad row
reset(); owe(100); H.bad['r7=1'] = true
check(Stores.flushAll({ background = true }) == false, 'bad row: answers false')
do
    local owed = {}
    for unit in pairs(Stores._dirty) do owed[#owed + 1] = unit end
    check(#owed == 1 and owed[1] == 'row:r7' and Stores._quarantine['row:r7'] ~= nil, 'bad row: only it is owed, and waits')
    check(#H.commits == 4 + 25, 'bad row: only its batch is written again (' .. #H.commits .. ')')
end

-- What changes while an earlier batch is out
local function lastBatchRow()   -- a row of the last transaction, found by a pass that changes nothing
    reset(); owe(100); Stores.flushAll({ background = true })
    return H.commits[#H.commits][1]:match('^(r%d+)=')
end
local function during(fn)
    -- (the order of pairs may differ between passes: take a row that has not gone out when the first batch has)
    reset(); owe(100)
    local key
    H.during = function(n)
        if n ~= 1 then return end
        for unit in pairs(Stores._dirty) do key = unit:match('^row:(.+)$') break end
        fn(key)
    end
    local ok = Stores.flushAll({ background = true })
    return ok, key, sent()
end
check(lastBatchRow() ~= nil, 'a pass of 100 has a last batch')
do
    local ok, key, at = during(function(k) values[k] = 2; Stores.markDirty(Stores.unit('row', k)) end)
    check(ok and at[key .. '=2'] and #at[key .. '=2'] == 1 and not at[key .. '=1'], 'changed meanwhile: written as it is now, once')

    ok, key, at = during(function(k) Stores.flushNow(Stores.unit('row', k)) end)
    check(ok and #at[key .. '=1'] == 1, 'saved meanwhile: not written twice')

    ok, key, at = during(function(k) Stores._inflight['row:' .. k] = true end)
    check(ok == false and not at[key .. '=1'] and Stores._dirty['row:' .. key] ~= nil, 'being written meanwhile: left owed, answers false')

    ok, key, at = during(function(k) Stores.saveAll({ Stores.unit('row', k), row('new') }) end)
    check(ok == false and not at[key .. '=1'] and not at['new=1'], 'tied to a new unit meanwhile: both wait')
    H.during = nil
    check(Stores.flushAll({ background = true }) == true, 'tied to a new unit meanwhile: the next pass writes them')
    at = sent()
    check(at[key .. '=1'][1] == at['new=1'][1], 'tied to a new unit meanwhile: in one transaction')
end

-- ---- a character's row and position ----

local function player(source, charId)
    local p = { source = source, charId = charId, metadata = { look = 1 }, fullName = 'P' .. source, x = source * 10.0 }
    function p:getCoords() return { x = self.x, y = 2.0, z = 3.0, w = 90.0 } end
    Players[source] = p
    return p
end
--- What an UPDATE sets, by column, or nil when its `?`s and values do not match.
local function columns(q)
    local out, i = {}, 0
    for col, v in q.query:gmatch('`(%w+)`=([%w_?]+)') do
        if v == '?' then i = i + 1; out[col] = q.values[i] else out[col] = v end
    end
    return i == #q.values and out or nil
end

do
    local p = player(1, 501)
    PlayerRows.markDirty(1); PlayerRows.markPosition(1)
    local queries, confirm = PlayerRows.pending(p)
    local c = #queries == 1 and columns(queries[1])
    check(c and c.health == 200 and c.armour == 50 and c.isDead == 0 and c.x == 10.0 and c.heading == 90.0 and c.charId == 501
        and c.metadata == nil and c.lastPlayed == 'CURRENT_TIMESTAMP', 'row and position are one UPDATE, each value on its column')
    p.x = 99.0; PlayerRows.markPosition(1)      -- moved while the write was out
    confirm()
    check(PlayerRows._dirty[1] == nil and PlayerRows._dirtyPos[1] ~= nil, 'the confirm clears only what was written')
    check(PlayerRows._lastPos[1].x == 10.0, 'the sweep measures from what is on disk')

    queries = PlayerRows.pending(p)
    c = #queries == 1 and columns(queries[1])
    check(c and c.x == 99.0 and c.health == nil and c.charId == 501, 'a position alone writes only itself')

    PlayerRows._dirtyPos[1] = nil; p._metadataDirty = 1; PlayerRows.markDirty(1)
    queries, confirm = PlayerRows.pending(p)
    c = #queries == 1 and columns(queries[1])
    check(c and c.metadata == '{}' and c.x == nil and c.charId == 501, 'metadata goes with the row when it changed')
    confirm()
    check(p._metadataDirty == nil and #PlayerRows.pending(p) == 0, 'nothing owed, nothing written')

    PlayerRows.markDirty(1); PlayerRows.markPosition(1)
    PlayerRows.freeze(p)
    Players[1] = nil
    local first = PlayerRows.pending(p)
    queries, confirm = PlayerRows.pending(p)    -- the first try failed
    c = #queries == 1 and columns(queries[1])
    check(c and c.health == 200 and c.x == 99.0 and first[1].query == queries[1].query and #first[1].values == #queries[1].values,
        'a character who left is written from what was kept, the same on a retry')
    confirm()
    check(#PlayerRows.pending(p) == 0, 'a character who left owes nothing once written')
end

do
    for src = 1, 150 do player(src, 1000 + src); PlayerRows.forget(src); PlayerRows.markSoon(src) end
    local sweep, seen, most = H.timers['player position sweep'], {}, 0
    for _ = 1, 10 do
        PlayerRows._dirty, PlayerRows._dirtyPos = {}, {}
        sweep()
        local n = 0
        for src in pairs(PlayerRows._dirty) do
            n = n + 1
            seen[src] = (seen[src] or 0) + (PlayerRows._dirtyPos[src] and 1 or 100)
        end
        most = math.max(most, n)
    end
    local all = true
    for src = 1, 150 do all = all and seen[src] == 1 end
    check(all, 'sweep: a round takes every player once, row and position together')
    check(most == 15, 'sweep: 15 of 150 at a time (' .. most .. ')')
    check(H.every['player position sweep']() == 3000, 'sweep: ten turns to the 30 s')
    Players = {}
end

-- ---- use rates ----

do
    VehicleStats._registry.oil = { consume = {} }
    VehicleStats._registry.tyres = { consume = {} }
    local reg = Registry.get('statUseRate')
    local names, owners = { 'oil', 'tyres' }, { 'a', 'b', 'c' }
    local function wrong()      -- against every ask there is, multiplied out
        for id = 1, 8 do
            for _, name in ipairs(names) do
                local want = 1.0
                for _, ask in pairs(reg.entries) do
                    if ask.vehicleId == id and ask.name == name then want = want * ask.multiplier end
                end
                if math.abs(VehicleStats.useRate(id, name) - want) > 1e-9 then return ('car %d %s'):format(id, name) end
            end
        end
    end
    VehicleStats.setUseRate('a', 1, 'oil', 2); VehicleStats.setUseRate('b', 1, 'oil', 3)
    check(VehicleStats.useRate(1, 'oil') == 6.0 and VehicleStats.useRate(1, 'tyres') == 1.0, 'rates: two asks multiply, on their stat only')
    H.vehicle('claimed', { from = 1, vehicleId = 2 })
    check(VehicleStats.useRate(1, 'oil') == 1.0 and VehicleStats.useRate(2, 'oil') == 6.0, 'rates: a claimed car keeps its asks')
    reg:sweepOwner('a')
    check(VehicleStats.useRate(2, 'oil') == 3.0, 'rates: a stopped resource takes its own back')

    math.randomseed(7)
    local bad
    for step = 1, 4000 do
        local roll, id = math.random(100), math.random(8)
        local owner, name = owners[math.random(3)], names[math.random(2)]
        if roll <= 60 then VehicleStats.setUseRate(owner, id, name, math.random(0, 30) / 10)
        elseif roll <= 85 then VehicleStats.clearUseRate(owner, id, name)
        elseif roll <= 90 then H.vehicle('deleted', { vehicleId = id })
        elseif roll <= 97 then H.vehicle('claimed', { from = id, vehicleId = id % 8 + 1 })
        else reg:sweepOwner(owner) end
        bad = wrong()
        if bad then bad = ('step %d: %s'):format(step, bad) break end
    end
    check(not bad, 'rates: 4000 random changes match every ask multiplied out ' .. tostring(bad))
end

print(('%d passed, %d failed'):format(passes, failures))
os.exit(failures == 0 and 0 or 1)
