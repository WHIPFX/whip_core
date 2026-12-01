-- ============================================
-- NPC EXITS — why one of whip's NPCs got out of a car (developer mode, F8)
-- ============================================
--
-- With developer mode on (/w), the game that owns an NPC (client/npcs.lua's watch: only the owner runs one) prints to
-- F8 each time it starts getting out of a car or is out of one at once, and why:
--
--   * whip's side: what its brain says (the server's: server/npcs.lua pushBrain), and whether that takes it out: its
--     tasks (a step that ends a ride: Get Out, Go To...), someone to fight, running away, following, or no seat in a
--     car at all (it then stands at its post, out of the car). The server's reason for the last brain it sent.
--   * GTA's side: the AI tasks it is running (GET_IS_TASK_ACTIVE: alloc8or's eTaskTypeIndex numbers), the script task
--     on it (GET_SCRIPT_TASK_STATUS: TaskLeaveVehicle from any resource shows here), and the events it answers
--     (IS_PED_RESPONDING_TO_EVENT: alloc8or's eEventType order, which names no game build: a name may be off).
--   * the car: who drives it, who owns it and the NPC, how fast it goes, and how the NPC takes its driver; the NPC's
--     relationship group (client/npcs.lua RIDER_GROUP), whether it is a mission entity, its population type.
--
-- Its ride's watch seating it again (client/npcs.lua seat) is said in a line, and so is this game handing a riding NPC
-- to another. The same reason again prints one line, not the whole report. Nothing runs with developer mode off.

NpcExits = {}

local seen = {}   -- [netId] = { car, leaving, tries, said, seats }

local function on() return DevToolsOn ~= nil and DevToolsOn() == true end

-- GTA's AI tasks that say why a ped gets out (eTaskTypeIndex). Moving and on-foot ones are left out (always running).
local TASKS = {
    [2] = 'ExitVehicle', [15] = 'DoNothing', [32] = 'UseSequence', [38] = 'AmbientClips', [76] = 'Witness',
    [80] = 'ShockingEventWatch', [82] = 'ShockingEventGoto', [83] = 'ShockingEventHurryAway', [85] = 'ShockingEventReact',
    [86] = 'ShockingEventBackAway', [88] = 'ShockingEventStopAndStare', [89] = 'ShockingNiceCarPicture',
    [90] = 'ShockingEventThreatResponse', [93] = 'CarReactToVehicleCollision', [95] = 'CarReactToVehicleCollisionGetOut',
    [120] = 'Unalerted', [121] = 'StealVehicle', [122] = 'ReactToPursuit', [126] = 'Cower', [144] = 'ReactToGunAimedAt',
    [146] = 'DuckAndCover', [150] = 'InVehicleBasic', [151] = 'CarDriveWander', [152] = 'LeaveAnyCar',
    [155] = 'CarSetTempAction', [156] = 'BringVehicleToHalt', [157] = 'CarDrive', [160] = 'EnterVehicle',
    [163] = 'EnterVehicleSeat', [164] = 'CloseVehicleDoorFromInside', [165] = 'InVehicleSeatShuffle',
    [166] = 'OpenVehicleDoorFromInside', [167] = 'ExitVehicleSeat', [168] = 'CloseVehicleDoorFromOutside',
    [169] = 'ControlVehicle', [175] = 'ReactToBeingJacked', [176] = 'ReactToBeingAskedToLeaveVehicle',
    [195] = 'GoToCarDoorAndStandStill', [196] = 'MoveGoToVehicleDoor', [197] = 'SetPedInVehicle',
    [198] = 'SetPedOutOfVehicle', [205] = 'MoveGoToPoint', [215] = 'ExhaustedFlee', [217] = 'ScenarioFlee',
    [218] = 'SmartFlee', [220] = 'WalkAway', [221] = 'Wander', [222] = 'WanderInArea', [224] = 'GoToPointAnyMeans',
    [226] = 'FollowLeaderAnyMeans', [238] = 'MoveFollowNavMesh', [343] = 'Combat', [352] = 'ThreatResponse',
    [354] = 'StandGuardFSM', [358] = 'StandGuard', [430] = 'SearchForUnknownThreat', [445] = 'ReactAndFlee',
    [446] = 'Sidestep', [447] = 'CallPolice', [448] = 'ReactInDirection', [453] = 'VehicleGoTo', [467] = 'VehicleCruiseNew',
    [469] = 'VehicleStop', [472] = 'VehicleFlee', [506] = 'VehicleNoDriver', [513] = 'VehicleGotoLongRange',
    [514] = 'VehicleWait',
}
local LAST_TASK = 530

-- GTA's ped events, 0 on (eEventType, in alloc8or's order: no game build given, so a name may be one out).
local EVENTS = {
    'ACQUAINTANCE_PED_DISLIKE', 'ACQUAINTANCE_PED_HATE', 'ACQUAINTANCE_PED_LIKE', 'ACQUAINTANCE_PED_RESPECT',
    'ACQUAINTANCE_PED_WANTED', 'ACQUAINTANCE_PED_DEAD', 'AGITATED', 'AGITATED_ACTION', 'ENCROACHING_PED', 'CALL_FOR_COVER',
    'CAR_UNDRIVEABLE', 'CLIMB_LADDER_ON_ROUTE', 'CLIMB_NAVMESH_ON_ROUTE', 'COMBAT_TAUNT', 'COMMUNICATE_EVENT',
    'COP_CAR_BEING_STOLEN', 'CRIME_REPORTED', 'DAMAGE', 'DEAD_PED_FOUND', 'DEATH', 'DRAGGED_OUT_CAR', 'DUMMY_CONVERSION',
    'EXPLOSION', 'EXPLOSION_HEARD', 'FIRE_NEARBY', 'FLUSH_TASKS', 'FOOT_STEP_HEARD', 'GET_OUT_OF_WATER', 'GIVE_PED_TASK',
    'GUN_AIMED_AT', 'HELP_AMBIENT_FRIEND', 'INJURED_CRY_FOR_HELP', 'CRIME_CRY_FOR_HELP', 'IN_AIR', 'IN_WATER',
    'INCAPACITATED', 'LEADER_ENTERED_CAR_AS_DRIVER', 'LEADER_ENTERED_COVER', 'LEADER_EXITED_CAR_AS_DRIVER',
    'LEADER_HOLSTERED_WEAPON', 'LEADER_LEFT_COVER', 'LEADER_UNHOLSTERED_WEAPON', 'MELEE_ACTION', 'MUST_LEAVE_BOAT',
    'NEW_TASK', 'NONE', 'OBJECT_COLLISION', 'ON_FIRE', 'OPEN_DOOR', 'SHOVE_PED', 'PED_COLLISION_WITH_PED',
    'PED_COLLISION_WITH_PLAYER', 'PED_ENTERED_MY_VEHICLE', 'PED_JACKING_MY_VEHICLE', 'PED_ON_CAR_ROOF', 'PED_TO_CHASE',
    'PED_TO_FLEE', 'PLAYER_COLLISION_WITH_PED', 'PLAYER_LOCK_ON_TARGET', 'POTENTIAL_BE_WALKED_INTO', 'POTENTIAL_BLAST',
    'POTENTIAL_GET_RUN_OVER', 'POTENTIAL_WALK_INTO_FIRE', 'POTENTIAL_WALK_INTO_OBJECT', 'POTENTIAL_WALK_INTO_VEHICLE',
    'PROVIDING_COVER', 'RADIO_TARGET_POSITION', 'RAN_OVER_PED', 'REACTION_COMBAT_VICTORY', 'REACTION_ENEMY_PED',
    'REACTION_INVESTIGATE_DEAD_PED', 'REACTION_INVESTIGATE_THREAT', 'REQUEST_HELP_WITH_CONFRONTATION',
    'RESPONDED_TO_THREAT', 'REVIVED', 'SCRIPT_COMMAND', 'SHOCKING_BROKEN_GLASS', 'SHOCKING_CAR_ALARM', 'SHOCKING_CAR_CHASE',
    'SHOCKING_CAR_CRASH', 'SHOCKING_BICYCLE_CRASH', 'SHOCKING_CAR_PILE_UP', 'SHOCKING_CAR_ON_CAR',
    'SHOCKING_DANGEROUS_ANIMAL', 'SHOCKING_DEAD_BODY', 'SHOCKING_DRIVING_ON_PAVEMENT', 'SHOCKING_BICYCLE_ON_PAVEMENT',
    'SHOCKING_ENGINE_REVVED', 'SHOCKING_EXPLOSION', 'SHOCKING_FIRE', 'SHOCKING_GUN_FIGHT', 'SHOCKING_GUNSHOT_FIRED',
    'SHOCKING_HELICOPTER_OVERHEAD', 'SHOCKING_PARACHUTER_OVERHEAD', 'SHOCKING_PED_KNOCKED_INTO_BY_PLAYER',
    'SHOCKING_HORN_SOUNDED', 'SHOCKING_IN_DANGEROUS_VEHICLE', 'SHOCKING_INJURED_PED', 'SHOCKING_MAD_DRIVER',
    'SHOCKING_MAD_DRIVER_EXTREME', 'SHOCKING_MAD_DRIVER_BICYCLE', 'SHOCKING_MUGGING',
    'SHOCKING_NON_VIOLENT_WEAPON_AIMED_AT', 'SHOCKING_PED_RUN_OVER', 'SHOCKING_PED_SHOT', 'SHOCKING_PLANE_FLY_BY',
    'SHOCKING_POTENTIAL_BLAST', 'SHOCKING_PROPERTY_DAMAGE', 'SHOCKING_RUNNING_PED', 'SHOCKING_RUNNING_STAMPEDE',
    'SHOCKING_SEEN_CAR_STOLEN', 'SHOCKING_SEEN_CONFRONTATION', 'SHOCKING_SEEN_GANG_FIGHT', 'SHOCKING_SEEN_INSULT',
    'SHOCKING_SEEN_MELEE_ACTION', 'SHOCKING_SEEN_NICE_CAR', 'SHOCKING_SEEN_PED_KILLED', 'SHOCKING_SEEN_VEHICLE_TOWED',
    'SHOCKING_SEEN_WEAPON_THREAT', 'SHOCKING_SEEN_WEIRD_PED', 'SHOCKING_SEEN_WEIRD_PED_APPROACHING', 'SHOCKING_SIREN',
    'SHOCKING_STUDIO_BOMB', 'SHOCKING_VISIBLE_WEAPON', 'SHOT_FIRED', 'SHOT_FIRED_BULLET_IMPACT', 'SHOT_FIRED_WHIZZED_BY',
    'FRIENDLY_AIMED_AT', 'FRIENDLY_FIRE_NEAR_MISS', 'SHOUT_BLOCKING_LOS', 'SHOUT_TARGET_POSITION',
    'STATIC_COUNT_REACHED_MAX', 'STUCK_IN_AIR', 'SUSPICIOUS_ACTIVITY', 'SWITCH_2_NM_TASK', 'UNIDENTIFIED_PED',
    'VEHICLE_COLLISION', 'VEHICLE_DAMAGE_WEAPON', 'VEHICLE_ON_FIRE', 'WHISTLING_HEARD', 'DISTURBANCE', 'ENTITY_DAMAGED',
    'ENTITY_DESTROYED', 'WRITHE', 'HURT_TRANSITION', 'PLAYER_UNABLE_TO_ENTER_VEHICLE', 'SCENARIO_FORCE_ACTION',
    'STAT_VALUE_CHANGED', 'PLAYER_DEATH', 'PED_SEEN_DEAD_PED',
}

-- Script tasks a resource can have given it (GET_SCRIPT_TASK_STATUS: 7 = none of that kind).
local SCRIPT_TASKS = {
    'LEAVE_VEHICLE', 'LEAVE_ANY_VEHICLE', 'EVERYONE_LEAVE_VEHICLE', 'ENTER_VEHICLE', 'STAND_STILL', 'GO_STRAIGHT_TO_COORD',
    'FOLLOW_NAV_MESH_TO_COORD', 'FOLLOW_TO_OFFSET_OF_ENTITY', 'WANDER_IN_AREA', 'WANDER_STANDARD', 'SMART_FLEE_PED',
    'SMART_FLEE_POINT', 'COMBAT', 'GUARD_CURRENT_POSITION', 'START_SCENARIO_IN_PLACE', 'PLAY_ANIM', 'PERFORM_SEQUENCE',
    'VEHICLE_DRIVE_TO_COORD_LONGRANGE', 'VEHICLE_DRIVE_WANDER', 'VEHICLE_FOLLOW',
}
local scriptHash = {}
for _, n in ipairs(SCRIPT_TASKS) do scriptHash[n] = GetHashKey('SCRIPT_TASK_' .. n) end

local RELATION = { [0] = 'companion', [1] = 'respect', [2] = 'like', [3] = 'neutral', [4] = 'dislike', [5] = 'hate',
                   [255] = 'pedestrians' }

-- whip's NPC groups (client/npcs.lua): a relationship group's hash is its name's.
local GROUPS = { [GetHashKey('WHIP_NPC')] = 'WHIP_NPC (neutral to players)',
                 [GetHashKey('WHIP_NPC_RIDER')] = 'WHIP_NPC_RIDER (friendly with players)',
                 [GetHashKey('WHIP_NPC_FOE')] = 'WHIP_NPC_FOE (held as a foe)' }

local function say(fmt, ...) print(('[whip_core:npcs] ' .. fmt):format(...)) end

local function seatOf(car, ped)
    for s = -1, GetVehicleMaxNumberOfPassengers(car) - 1 do
        if GetPedInVehicleSeat(car, s) == ped then return s end
    end
    return nil
end

--- Who runs an entity: 'this game', or a player by server id.
local function owner(e)
    local o = NetworkGetEntityOwner(e)
    if o == PlayerId() then return 'this game' end
    if o == nil or o == -1 then return 'nobody here' end
    return ('player %d'):format(GetPlayerServerId(o))
end

--- Who drives `car`, and how the NPC takes them.
local function driver(car, ped)
    local d = GetPedInVehicleSeat(car, -1)
    if d == 0 then return 'nobody' end
    if d == ped then return 'it' end
    local rel = RELATION[GetRelationshipBetweenPeds(ped, d)] or tostring(GetRelationshipBetweenPeds(ped, d))
    if d == PlayerPedId() then return ('you (it takes you as %s)'):format(rel) end
    if IsPedAPlayer(d) then
        return ('player %d (it takes them as %s)'):format(GetPlayerServerId(NetworkGetPlayerIndexFromPed(d)), rel)
    end
    return ('an NPC (it takes it as %s)'):format(rel)
end

local function label(t)
    local d = DirectorSteps.get(t)
    return d and d.label or tostring(t)
end

--- What whip itself has it do, from its brain, and whether that takes it out of the car: ('asked' | 'not asked', text).
local function whipSide(ped, w)
    local b = w.brain or {}
    local job = b.job
    if job and type(job.list) == 'table' and #job.list > 0 then
        local names, out = {}, nil
        for _, s in ipairs(job.list) do
            names[#names + 1] = label(s.t)
            if not out and DirectorSteps.is(s.t, 'endsRide') then out = label(s.t) end
        end
        local text = ('its tasks are playing: %s'):format(table.concat(names, ', '))
        if out then return 'asked', text .. (' (%s takes it out of a car)'):format(out) end
        return 'not asked', text
    end
    if #(b.targets or {}) > 0 then return 'asked', ('it has %d to fight: GTA gets it out to fight'):format(#b.targets) end
    if b.attack then return 'asked', 'it attacks something (NPC Attacks): GTA gets it out to do it' end
    if b.flee then return 'asked', 'it runs from someone (NPC Runs Away)' end
    if b.follow then return 'asked', 'it follows someone (NPC Follow): it walks after them' end
    if not b.ride then
        return 'asked', 'its brain gives it no seat in a car, so it stands (or walks back to) its post, out of the car'
    end
    return 'not asked', ('it rides this car, seat %s, with no tasks: whip keeps it in its seat'):format(tostring(b.ride.seat))
end

--- GTA's side: its AI tasks, the script task on it, the events it answers. A short key too, to tell a repeat.
local function gtaSide(ped)
    local tasks, script, events = {}, {}, {}
    for i = 0, LAST_TASK do
        if TASKS[i] and GetIsTaskActive(ped, i) then tasks[#tasks + 1] = ('%s (%d)'):format(TASKS[i], i) end
    end
    for _, n in ipairs(SCRIPT_TASKS) do
        local st = GetScriptTaskStatus(ped, scriptHash[n])
        if st ~= 7 then script[#script + 1] = ('%s (status %d)'):format(n, st) end
    end
    for i, n in ipairs(EVENTS) do
        if IsPedRespondingToEvent(ped, i - 1) then events[#events + 1] = ('%s? (%d)'):format(n, i - 1) end
    end
    local key = table.concat(tasks, ',') .. '|' .. table.concat(script, ',') .. '|' .. table.concat(events, ',')
    return tasks, script, events, key
end

local function list(t) return #t > 0 and table.concat(t, ', ') or 'none' end

local function report(ped, w, car, how, s)
    local verdict, whip = whipSide(ped, w)
    local tasks, script, events, key = gtaSide(ped)
    local b = w.brain or {}
    s.tries = (s.tries or 0) + 1
    local name = ('NPC %s'):format(tostring(w.id))
    if s.said == key .. verdict then
        say('%s %s again (%d times now), for the same reasons as above', name, how, s.tries)
        return
    end
    s.said = key .. verdict
    local carNet = NetworkGetEntityIsNetworked(car) and NetworkGetNetworkIdFromEntity(car) or 0
    say('%s %s (car %d, seat %s, %d km/h)', name, how, carNet, tostring(seatOf(car, ped) or s.seat or '?'),
        math.floor(GetEntitySpeed(car) * 3.6 + 0.5))
    say('  whip %s it to: %s', verdict == 'asked' and 'ASKED' or 'did NOT ask', whip)
    say('  its brain: ride %s, reacts to danger %s, last sent by the server because: %s',
        b.ride and ('car %s seat %s'):format(tostring(b.ride.net), tostring(b.ride.seat)) or 'none',
        (b.conditions and b.conditions.reacts) and 'ON' or 'off', tostring(b.why or '?'))
    if b.ride and b.ride.net ~= carNet then say('  (its ride is another car than this one)') end
    local g = GetPedRelationshipGroupHash(ped)
    say('  the NPC: group %s, mission entity %s, population type %s', GROUPS[g] or tostring(g),
        IsEntityAMissionEntity(ped) and 'yes' or 'no', tostring(GetEntityPopulationType(ped)))
    say('  GTA tasks on it: %s', list(tasks))
    say('  script task on it: %s', list(script))
    say('  GTA events it answers: %s', list(events))
    say('  the car: driven by %s; the car is run by %s, the NPC by %s', driver(car, ped), owner(car), owner(ped))
end

local function lookAt(ped, w)
    local s = seen[w.netId]
    if not s or s.ped ~= ped then s = { ped = ped }; seen[w.netId] = s end   -- (a network id used again: a new ped)
    local car = GetVehiclePedIsIn(ped, false)
    local from = car ~= 0 and car or s.car
    if GetIsTaskActive(ped, 2) and from and from ~= 0 and DoesEntityExist(from) then   -- CTaskExitVehicle
        if not s.leaving then report(ped, w, from, 'is getting out of its car', s) end
        s.leaving = true
    elseif car == 0 and s.car and s.car ~= 0 and DoesEntityExist(s.car) and not s.leaving then
        report(ped, w, s.car, 'is out of its car (no getting out seen: put out at once)', s)
    else
        s.leaving = false
    end
    if car ~= 0 then s.seat = seatOf(car, ped) or s.seat end
    s.car = car
end

local function seatedAgain(w)
    local s = seen[w.netId]
    if not s then return end   -- (not looked at yet: nothing it came out of was seen)
    s.seats = (s.seats or 0) + 1
    s.leaving = false
    say('NPC %s: its ride put it back in its seat (%s now)', tostring(w.id), s.seats == 1 and 'once' or (s.seats .. ' times'))
end

local function lostIt(w, ped)
    if not (w.brain and w.brain.ride) then return end
    say('NPC %s rides a car, and this game no longer runs it: %s does now (its brain goes to that game)', tostring(w.id),
        ped and DoesEntityExist(ped) and owner(ped) or 'nobody (it is gone)')
end

-- A slip in this report must never stop the watch it runs in: said once, and the NPC goes on.
local failed = false
local function safely(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok and not failed then
        failed = true
        say('the NPC exit report failed (the NPCs are not affected): %s', tostring(err))
    end
end

--- Each look of client/npcs.lua's watch at an NPC this game owns: says it getting out of a car.
function NpcExits.look(ped, w)
    if on() then safely(lookAt, ped, w) end
end

--- Its ride's watch seated it again (client/npcs.lua seat).
function NpcExits.seated(w)
    if on() then safely(seatedAgain, w) end
end

--- This game no longer runs it (another game does now, or it is gone): said for one that rides.
function NpcExits.lost(w, ped)
    seen[w.netId] = nil
    if on() then safely(lostIt, w, ped) end
end
