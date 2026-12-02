-- ============================================
-- SKILL CHECKS — one reading of the settings, for both sides
-- ============================================
--
-- whip has three skill checks of its own, its games: the sweet spot ('sweetspot'), pins ('pins') and the wire
-- ('wire'), each with its difficulties in config.lua (section 10). The client draws a check from a game and a
-- difficulty and the server times the answer from the same ones (server/skillcheck.lua), so both read them here: a
-- name the server accepts is always one the client can draw, and a setting a check cannot be drawn from is refused
-- on both with the same sentence.
--
-- Widths are written in config.lua in percent (of the sweet spot's bar, of a pin's rise); the page gets them as
-- shares of it (0-1). The wire's length and width are pixels at 1440p, as the page draws them.
-- A caller can also bring its own numbers instead of a name (`{ game, level = { ... } }`): read the same way.

local DEFAULT = 'medium'

--- A positive number, or the default.
local function positive(v, default)
    v = tonumber(v)
    if not v or not (v > 0) or v == math.huge then return default end
    return v
end

--- A whole number, also when it travelled as 4.0 (through JSON), or nil.
local function whole(v)
    return type(v) == 'number' and math.tointeger(v) or nil
end

--- A number from lo to hi, or nil.
local function within(v, lo, hi)
    return type(v) == 'number' and v >= lo and v <= hi and v or nil
end

--- A clock per round (msPerSpot, msPerPin, msPerWire): above 0, or `default` when it is left out.
local function perRound(v, default, where, key)
    if v == nil then return default end
    if type(v) ~= 'number' or not (v > 0) or v == math.huge then
        return nil, ('%s: %s must be a number of milliseconds above 0'):format(where, key)
    end
    return v
end

--- `n` widths in percent, narrowing evenly from widest to narrowest, as shares (0-1).
local function narrowing(n, widest, narrowest)
    local out = {}
    for i = 1, n do
        local t = n > 1 and (i - 1) / (n - 1) or 0
        out[i] = (widest - (widest - narrowest) * t) / 100
    end
    return out
end

-- The blue may be at most this wide (percent of the bar): wider, and the next spot's blue could not be put
-- clear of where the pick is.
local AREA_MAX = 60

--- THE SWEET SPOT: spots, area, widest, narrowest (percent of the bar), msPerSpot.
local function readSweetSpot(def, where)
    local spots = whole(def.spots)
    if not spots or spots < 1 or spots > 20 then
        return nil, ('%s needs spots, a whole number from 1 to 20'):format(where)
    end
    local area = within(def.area, 5, AREA_MAX)
    if not area then
        return nil, ('%s: area is how wide the blue is, in percent of the bar, from 5 to %d'):format(where, AREA_MAX)
    end
    local widest, narrowest = within(def.widest, 0.5, area), within(def.narrowest, 0.5, area)
    if not widest or not narrowest or narrowest > widest then
        return nil, ('%s: widest and narrowest are spot widths in percent of the bar, from 0.5 up to the area (%s), '
            .. 'widest the bigger'):format(where, tostring(area))
    end
    local ms, bad = perRound(def.msPerSpot, 1400, where, 'msPerSpot')
    if not ms then return nil, bad end
    return {
        -- Each spot narrower than the one before, evenly from widest to narrowest. The page reads one width per spot.
        spots = narrowing(spots, widest, narrowest),
        area = area / 100,
        rounds = spots,
        timeLimitMs = math.floor(ms * spots),
    }, nil, { spots = spots, area = area, widest = widest, narrowest = narrowest, msPerSpot = ms }
end

--- PINS: pins, widest, narrowest (percent of a pin's rise), msPerPin.
local function readPins(def, where)
    local pins = whole(def.pins)
    if not pins or pins < 1 or pins > 8 then
        return nil, ('%s needs pins, a whole number from 1 to 8'):format(where)
    end
    local widest, narrowest = within(def.widest, 3, 50), within(def.narrowest, 3, 50)
    if not widest or not narrowest or narrowest > widest then
        return nil, ('%s: widest and narrowest are band heights in percent of how far a pin rises, from 3 to 50, '
            .. 'widest the bigger'):format(where)
    end
    local ms, bad = perRound(def.msPerPin, 1000, where, 'msPerPin')
    if not ms then return nil, bad end
    return {
        -- Each pin's band narrower than the one before. The page reads one height per pin.
        pins = narrowing(pins, widest, narrowest),
        rounds = pins,
        timeLimitMs = math.floor(ms * pins),
    }, nil, { pins = pins, widest = widest, narrowest = narrowest, msPerPin = ms }
end

--- THE WIRE: wires, length, width (pixels at 1440p), touchMs, msPerWire.
local function readWire(def, where)
    local wires = whole(def.wires)
    if not wires or wires < 1 or wires > 6 then
        return nil, ('%s needs wires, a whole number from 1 to 6'):format(where)
    end
    local length = within(def.length, 230, 800)
    if not length then
        return nil, ('%s: length is how long each wire is, in pixels at 1440p, from 230 to 800'):format(where)
    end
    local width = within(def.width, 14, 50)
    if not width then
        return nil, ('%s: width is how wide each wire is, in pixels at 1440p, from 14 to 50'):format(where)
    end
    local touchMs = def.touchMs
    if touchMs == nil then touchMs = 900 end
    touchMs = within(touchMs, 100, 10000)
    if not touchMs then
        return nil, ('%s: touchMs is how long the dot may rub the edges before the wire shorts, 100 to 10000 ms'):format(where)
    end
    local ms, bad = perRound(def.msPerWire, 3800, where, 'msPerWire')
    if not ms then return nil, bad end
    return {
        wires = wires,
        length = length,
        width = width,
        touchMs = touchMs,
        rounds = wires,
        timeLimitMs = math.floor(ms * wires),
    }, nil, { wires = wires, length = length, width = width, touchMs = touchMs, msPerWire = ms }
end

-- whip's own games: what each is called, where its difficulties are in config.lua, the numbers a difficulty
-- has (GetSkillCheckSettings hands them out), and its reader. `hold`: a game with something held while it fills
-- (Config.SkillCheckHoldMs).
local GAMES = {
    sweetspot = { label = 'Sweet spot', config = 'SweetSpotDifficulty', hold = true, read = readSweetSpot,
                  keys = { 'spots', 'area', 'widest', 'narrowest', 'msPerSpot' } },
    pins      = { label = 'Pins', config = 'PinsDifficulty', hold = true, read = readPins,
                  keys = { 'pins', 'widest', 'narrowest', 'msPerPin' } },
    wire      = { label = 'Wire', config = 'WireDifficulty', hold = false, read = readWire,
                  keys = { 'wires', 'length', 'width', 'touchMs', 'msPerWire' } },
}

--- A game's difficulties as config.lua (or an admin in /whip Config) has them now: a table, maybe empty.
local function difficultiesOf(id)
    local t = type(Config) == 'table' and Config[GAMES[id].config] or nil
    return type(t) == 'table' and t or {}
end

--- Level names easiest first, as a list shows them: easy, medium, hard, then any other A to Z. Sorts `names` in place.
local LADDER = { easy = 1, medium = 2, hard = 3 }
---@param names string[]
---@return string[] names
function SortSkillLevels(names)
    table.sort(names, function(a, b)
        local x, y = LADDER[a] or 4, LADDER[b] or 4
        if x ~= y then return x < y end
        return a < b
    end)
    return names
end

--- whip's own skill check games, for what lists them and what checks a name:
---   SkillCheckBuiltIn.ids          the game ids in the order lists show them
---   SkillCheckBuiltIn.labels[id]   a game's name (nil: not one of whip's own, so another resource's, or none)
---   SkillCheckBuiltIn.levels(id)   its difficulty names as config.lua has them now, easiest first
SkillCheckBuiltIn = {
    ids = { 'sweetspot', 'pins', 'wire' },
    labels = { sweetspot = GAMES.sweetspot.label, pins = GAMES.pins.label, wire = GAMES.wire.label },
    levels = function(id)
        local out = {}
        if not GAMES[id] then return out end
        for name, def in pairs(difficultiesOf(id)) do
            if type(name) == 'string' and type(def) == 'table' then out[#out + 1] = name end
        end
        return SortSkillLevels(out)
    end,
}

--- The keys SkillCheckLevel's table form takes. Anything else (an old `{ checks = ... }` list) is refused, never
--- quietly read as the default.
local TABLE_KEYS = { difficulty = true, game = true, level = true }

--- The skill check a caller asked for, read and checked.
---
--- `difficulty` is a difficulty's name ('easy', 'medium', 'hard', or one the server owner added) of the sweet spot,
--- nil for 'medium', or a table: `{ difficulty = name, game = 'sweetspot' | 'pins' | 'wire' }` (game left out: the
--- sweet spot), or `{ game, level = { ... } }`: that game with the caller's own numbers instead of a named difficulty
--- (a tester, a check of its own). Each number means what it means in config.lua; holdMs and mouseSpeed default to
--- config.lua's.
---@param difficulty string|table|nil
---@return table|nil level  { game, name, rounds, holdMs, timeLimitMs, mouseSpeed, own?, ...the game's own } — what the page draws
---@return string|nil why   a sentence naming the problem, when there is no level
function SkillCheckLevel(difficulty)
    local game, own = 'sweetspot', nil
    if type(difficulty) == 'table' then
        for k in pairs(difficulty) do
            if not TABLE_KEYS[k] then
                return nil, "SkillCheck takes a difficulty ('easy', 'medium' or 'hard'), or { difficulty, game }, not a list of checks"
            end
        end
        if difficulty.game ~= nil then game = difficulty.game end
        if type(game) ~= 'string' or not GAMES[game] then
            return nil, ("no skill check game called '%s' of whip's own (it has sweetspot, pins and wire)"):format(tostring(game))
        end
        if difficulty.level ~= nil then
            if type(difficulty.level) ~= 'table' then
                return nil, ('SkillCheck { level } takes a table of the %s\'s numbers (%s)')
                    :format(GAMES[game].label:lower(), table.concat(GAMES[game].keys, ', '))
            end
            own = difficulty.level
        end
        difficulty = difficulty.difficulty
    end

    local g = GAMES[game]
    local def, name, where
    if own then
        def, name, where = own, 'own', "The skill check's own level"
    else
        if difficulty == nil then difficulty = DEFAULT end
        local levels = difficultiesOf(game)
        def = type(difficulty) == 'string' and levels[difficulty] or nil
        if type(def) ~= 'table' then
            local names = SkillCheckBuiltIn.levels(game)
            return nil, ("%s has no difficulty called '%s' (Config.%s has %s)")
                :format(g.label, tostring(difficulty), g.config, #names > 0 and table.concat(names, ', ') or 'none')
        end
        name, where = difficulty, 'Config.' .. g.config .. '.' .. difficulty
    end

    local level, bad, numbers = g.read(def, where)
    if not level then return nil, bad end

    local holdMs = positive(Config.SkillCheckHoldMs, 300)
    local mouseSpeed = positive(Config.SkillCheckMouseSpeed, 1.0)
    if own then
        holdMs = positive(def.holdMs, holdMs)
        mouseSpeed = positive(def.mouseSpeed, mouseSpeed)
        -- Kept on the level, as read, so the server can hand them to the client.
        numbers.holdMs = g.hold and holdMs or nil
        numbers.mouseSpeed = mouseSpeed
        level.own = numbers
    end
    level.game = game
    level.name = name
    level.holdMs = holdMs
    level.mouseSpeed = mouseSpeed
    return level
end

--- A game's settings as they are now (config.lua's, or what an admin changed in /whip Config), for a tool that
--- shows them: { game, label, holdMs?, mouseSpeed, difficulties = { easy = { ... }, ... } }, each difficulty with the
--- game's numbers. `game` is 'sweetspot' (the default), 'pins' or 'wire'; holdMs only for a game that holds
--- (the sweet spot, pins). nil for a game that is not whip's own. A copy: changing it changes nothing.
exports('GetSkillCheckSettings', function(game)
    if game == nil then game = 'sweetspot' end
    local g = type(game) == 'string' and GAMES[game] or nil
    if not g then return nil end
    local out = {
        game = game,
        label = g.label,
        holdMs = g.hold and positive(Config.SkillCheckHoldMs, 300) or nil,
        mouseSpeed = positive(Config.SkillCheckMouseSpeed, 1.0),
        difficulties = {},
    }
    for name, def in pairs(difficultiesOf(game)) do
        if type(name) == 'string' and type(def) == 'table' then
            local d = {}
            for _, k in ipairs(g.keys) do
                if type(def[k]) == 'number' then d[k] = def[k] end
            end
            out.difficulties[name] = d
        end
    end
    return out
end)
