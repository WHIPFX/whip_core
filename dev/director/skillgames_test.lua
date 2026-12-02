-- Skill Check (nodes_heist.lua player.skillCheck) with whip's own three games: the Game field (the sweet spot, pins,
-- the wire, then another resource's), How hard, Check for each, Couldn't start never shown for whip's own, the run
-- asking Skill.run for the game picked, a game that is not running, and the old 'ring' read as the sweet spot.
-- lua54 skillgames_test.lua [resources path/]   (from dev/director; default: the resources it is in)
local ROOT = arg[1] or (((arg[0] or ''):match('^(.*)[/\\]') or '.') .. '/../../../')
local CORE = ROOT .. 'whip_core/'
local realPrint = print
rawset(_G, 'GetCurrentResourceName', function() return 'whip_core' end)
rawset(_G, 'GetInvokingResource', function() return nil end)
rawset(_G, 'GetResourceState', function() return 'started' end)
rawset(_G, 'GetGameTimer', function() return 0 end)
rawset(_G, 'GetHashKey', function(s) local h = 0 for i = 1, #s do h = (h * 31 + s:byte(i)) % 4294967296 end return h end)
rawset(_G, 'GetConvar', function(_, d) return d end)
rawset(_G, 'GetConvarInt', function(_, d) return d end)
rawset(_G, 'vector2', function(x, y) return { x = x, y = y } end)
rawset(_G, 'vector3', function(x, y, z) return { x = x, y = y, z = z } end)
rawset(_G, 'vector4', function(x, y, z, w) return { x = x, y = y, z = z, w = w } end)
rawset(_G, 'exports', function() end)
rawset(_G, 'AddEventHandler', function() end)
rawset(_G, 'RegisterNetEvent', function() end)
rawset(_G, 'CreateThread', function(fn) fn() end)
rawset(_G, 'SetTimeout', function() end)
rawset(_G, 'Citizen', { CreateThreadNow = function(fn) fn() end })
rawset(_G, 'print', function() end)
rawset(_G, 'json', { decode = nil })
rawset(_G, 'IsDuplicityVersion', function() return true end)
for _, g in ipairs({ 'Config', 'Npcs', 'Stores', 'Inventory', 'Money', 'Bubbles', 'Conversations', 'RuntimePoints',
                     'Zones', 'PropSets', 'Doors', 'GroundItems', 'Jobs', 'Permissions', 'Character', 'PlayerFlags', 'EmoteList',
                     'DirectorLore', 'DirectorBand', 'DirectorTakes', 'Actors', 'Audience', 'SecureEvent', 'SecureCallback',
                     'Items', 'Bank', 'Blips', 'Stats', 'Interactions', 'PlayerText', 'Vision', 'Guards', 'VehicleDamage',
                     'Containers', 'TimedAction' }) do
    _G[g] = _G[g] or {}
end
RuntimePoints.LIFT = { vehicle = 0, ground = 0, container = 0 }   -- (read as the heist cards load)
-- The real settings: config.lua's three games, read by shared/skillcheck.lua.
dofile(CORE .. 'config.lua')
dofile(CORE .. 'shared/skillcheck.lua')
dofile(CORE .. 'shared/registry.lua')
dofile(CORE .. 'shared/director/kit.lua')
dofile(CORE .. 'shared/director/steps.lua')
dofile(CORE .. 'shared/director/things.lua')
rawset(_G, 'Director', { catalogueChanged = function() end })

-- Another resource's games (server/skillcheck.lua SkillGames): one that needs something to start, as the phone's do.
local REROUTE = { id = 'phone.reroute', label = 'Reroute', needs = true, levelNames = { 'easy', 'medium', 'hard' },
                  levels = { easy = {}, medium = {}, hard = {} } }
local others, listeners = {}, {}
rawset(_G, 'SkillGames', {
    get = function(id) return others[id] end,
    list = function()
        local out = {}
        for id, g in pairs(others) do out[#out + 1] = { id = id, label = g.label, levels = g.levelNames, needs = g.needs } end
        return out
    end,
    onChange = function(fn) listeners[#listeners + 1] = fn end,
})
-- The server's skill check: what it was asked, and what it answers.
local asked, answer = {}, { true }
rawset(_G, 'Skill', { run = function(src, diff, opts, owner)
    asked[#asked + 1] = { src = src, diff = diff, game = opts and opts.game, tag = opts and opts.tag, owner = owner }
    return table.unpack(answer)
end })

dofile(CORE .. 'server/director/fields.lua')
dofile(CORE .. 'server/director/effects.lua')
dofile(CORE .. 'server/director/nodes.lua')
dofile(CORE .. 'server/director/runtime.lua')
for _, f in ipairs({ 'nodes_core', 'nodes_heist' }) do
    local ok, err = pcall(dofile, CORE .. 'server/director/' .. f .. '.lua')
    if not ok then realPrint('load ' .. f .. ': ' .. tostring(err)) end
end
-- Who a card acts for (server/director/main.lua): the run's starter, while in the run.
rawset(Director, 'playerOf', function(ctx)
    local s = ctx.run.starter
    return (s and ctx:isPlayer(s)) and s or nil
end)
local events = {}
rawset(Director, 'event', function(_, _, what, src, detail) events[#events + 1] = { what = what, src = src, detail = detail } end)

local R = DirectorRuntime
local now = 0
R.setPorts({ log = function() end, now = function() return now end,
             thread = function(fn) fn() end, threadNow = function(fn) fn() end })
R.bridge('scenario.started')

local pass, fail = 0, 0
local function ok(c, name, extra)
    if c then pass = pass + 1 else fail = fail + 1; realPrint('FAIL ' .. name .. (extra ~= nil and ('  ' .. tostring(extra)) or '')) end
end
local function has(list, v) for _, x in ipairs(list or {}) do if x == v then return true end end return false end

local def = DirectorNodes.get('player.skillCheck')
ok(def ~= nil, 'the card is defined')
def = def or { _fields = {}, props = {} }

-- 1. The Game field: whip's own three first, named; another resource's after them once it is running.
local gameF, diffF = def._fields.game or {}, def._fields.difficulty or {}
local opts = gameF.options or {}
ok(opts[1] == 'sweetspot' and opts[2] == 'pins' and opts[3] == 'wire', 'whip\'s own three first', table.concat(opts, ','))
ok((gameF.optionLabels or {}).pins == 'Pins' and (gameF.optionLabels or {}).wire == 'Wire', 'named')
ok(gameF.default == 'sweetspot', 'the sweet spot by default')
ok(has(diffF.options, 'easy') and has(diffF.options, 'medium') and has(diffF.options, 'hard'), 'How hard: easy, medium, hard')
others['phone.reroute'] = REROUTE
for _, fn in ipairs(listeners) do fn() end
ok(opts[4] == 'phone.reroute' and #opts == 4, 'another resource\'s game after them', table.concat(opts, ','))
ok(opts[1] == 'sweetspot' and opts[3] == 'wire', 'whip\'s own kept when the games change')

-- 2. Check: a difficulty each game has, one it has not, a game that is not running.
ok(def.check({ game = 'pins', difficulty = 'hard' }) == nil, 'pins at hard is fine')
ok(def.check({ game = 'wire', difficulty = 'easy' }) == nil, 'the wire at easy is fine')
local why = def.check({ game = 'wire', difficulty = 'expert' })
ok(type(why) == 'string' and why:find('Wire has no "expert" level', 1, true) ~= nil, 'a level the wire has not got', why)
why = def.check({ game = 'sweetspot', difficulty = 'expert' })
ok(type(why) == 'string' and why:find('Sweet spot', 1, true) ~= nil, 'a level the sweet spot has not got', why)
local w, level = def.check({ game = 'phone.gone', difficulty = 'hard' })
ok(type(w) == 'string' and level == 'warning', 'a game that is not running: a warning', w)
ok(def.check({ game = 'phone.reroute', difficulty = 'hard' }) == nil, 'another resource\'s game at its level')

-- 3. Couldn't start: never for whip's own; for a game that needs something.
for _, g in ipairs({ 'sweetspot', 'pins', 'wire' }) do
    ok(DirectorNodes.pinUnused(def, { game = g }, 'notStarted') == true, 'no Couldn\'t start for ' .. g)
end
ok(DirectorNodes.pinUnused(def, { game = 'phone.reroute' }, 'notStarted') == false, 'Couldn\'t start for a phone game')
ok(DirectorNodes.pinUnused(def, {}, 'notStarted') == true, 'none for the default')

-- 4. A run: the game and difficulty picked go to Skill.run; how it answers picks the way on.
local function N(id, ty, props) return { id = id, type = ty, def = DirectorNodes.get(ty), props = props or {} } end
local runs = 0
local function play(props, ans)
    asked, events, answer = {}, {}, ans or { true }
    runs = runs + 1
    local to = function(node) return { { node = node, pin = 'in' } } end
    local g = { nodes = { s = N('s', 'scenario.started'), c = N('c', 'player.skillCheck', props), win = N('win', 'scenario.succeed'),
                          lose = N('lose', 'scenario.fail'), none = N('none', 'scenario.fail') },
                vars = {}, settings = {}, events = { ['scenario.started'] = { 's' } }, world = {},
                out = { s = { out = to('c') }, c = { passed = to('win'), failed = to('lose'), notStarted = to('none') } } }
    local run = assert(R.start(g, { scenarioId = 'sk' .. runs, starter = 7 }))
    run.players[7] = true
    for _ = 1, 6 do R.pass(); now = now + 50 end
    local out = nil
    for _, e in ipairs(R.trace(run)) do if e.node == 'c' and (e.kind == 'out' or e.kind == 'resume') then out = e.pin end end
    return out
end
ok(play({ game = 'pins', difficulty = 'hard' }) == 'passed', 'pins passed: Passed')
ok(asked[1] and asked[1].game == 'pins' and asked[1].diff == 'hard' and asked[1].src == 7, 'asked for pins at hard',
    asked[1] and (tostring(asked[1].game) .. ' ' .. tostring(asked[1].diff)))
ok(asked[1] and asked[1].tag ~= nil, 'with the run\'s tag')
ok(play({ game = 'wire', difficulty = 'easy' }, { false, 'failed' }) == 'failed', 'the wire missed: Missed')
ok(asked[1] and asked[1].game == 'wire', 'asked for the wire')
ok(play({ difficulty = 'medium' }) == 'passed' and asked[1] and asked[1].game == 'sweetspot', 'no game: the sweet spot')
ok(play({ game = 'phone.reroute', difficulty = 'hard' }, { false, 'not started' }) == 'notStarted', 'a phone game they had no phone for')
ok(play({ game = 'phone.gone', difficulty = 'hard' }) == 'notStarted' and #asked == 0, 'a game not running: Couldn\'t start, nothing asked')

-- 5. A scenario saved when whip's own was called 'ring' reads as the sweet spot.
ok(def.v == 2 and def.upgrade and def.upgrade({ game = 'ring' }).game == 'sweetspot', 'ring reads as the sweet spot')
ok(def.upgrade and def.upgrade({ game = 'pins' }).game == 'pins', 'pins left as it is')

realPrint(('%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
