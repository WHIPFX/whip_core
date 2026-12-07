-- ============================================
-- THE LOADING SCREEN — client/loadscreen.lua
-- ============================================
--
-- On joining, a loading screen with `loadscreen_manual_shutdown` (whip_loadingscreen has it) is still up when whip's
-- scripts start: the game has loaded, and FiveM's own in-between view (a camera on a bridge) never showed. whip builds
-- the landing page's shot behind it (client/landing.lua), then hands over:
--
--   1. the shot is on the game's screen, under the loading screen;
--   2. the loading screen is sent the shot's camera ('whip:land'): its 3D map flies onto it, holds it, and fades away
--      with everything but the logo, so the game's own picture shows through (whip_loadingscreen/html/js/map.js);
--   3. the landing page comes up under it, its logo where the loading screen's has settled, and the loading screen
--      is closed.
--
-- Nothing comes back from the loading screen's page: the hand-over runs on the times sent with it (HANDOVER). A
-- loading screen that knows nothing of this simply goes at the end. Without a landing page it fades to black
-- (handOver(nil)) and the character screen carries on from the black, as it always has.
--
-- IS IT UP? FiveM's SendLoadingScreenMessage answers false once the loading screen's page has gone (and prints a line
-- in the client console about it). Without a resource that holds it up (`loadscreen_manual_shutdown` beside its
-- `loadscreen`, as FiveM reads it), it is gone before whip's scripts run, so it is not asked. With one, it is asked:
-- on a join it is up; on a whip_core restart or a reconnect it has gone, and FiveM prints its line once. Once false it
-- stays false.
--
--   LoadScreen.isUp()              still up?
--   LoadScreen.handOver(cam, show) yields: fly onto cam ({ x, y, z, rotX, rotY, rotZ, fov }, the game's picture under
--                                  the loading screen already) and fade to it; show() puts the landing page up just
--                                  before the loading screen goes. cam nil: the game's picture black, then a fade
--                                  to black.
--   LoadScreen.close()             away now, no hand-over

LoadScreen = {}

-- The hand-over's times, in ms: the map's flight onto the shot, held still on it, the fade to the game; the fade to
-- black when there is no landing page.
local HANDOVER = { flyMs = 2600, holdMs = 300, fadeMs = 900, blackMs = 600 }

-- Between putting the landing page up and closing the loading screen: the page's next frame has drawn it, so no frame
-- shows neither logo (the two are the same logo, in the same place).
local SWAP_MS = 100

-- A message takes about a frame to reach the loading screen's page, and its own timers start from there.
local LAG_MS = 50

local _up = nil   -- nil: not asked yet; then true, or false once gone (it never comes back)

local function send(msg)
    return SendLoadingScreenMessage(json.encode(msg)) == true
end

--- Does a resource hold the loading screen up after the game has loaded? FiveM reads `loadscreen_manual_shutdown`
--- only on a resource that also has a `loadscreen`.
---@return boolean
local function manualShutdown()
    for i = 0, GetNumResources() - 1 do
        local res = GetResourceByFindIndex(i)
        if res and GetResourceMetadata(res, 'loadscreen', 0) and GetResourceMetadata(res, 'loadscreen_manual_shutdown', 0) then
            return true
        end
    end
    return false
end

--- Is a loading screen still up?
---@return boolean
function LoadScreen.isUp()
    if _up == false then return false end
    if _up == nil and not manualShutdown() then
        _up = false   -- none held up: gone already, nothing to ask
        return false
    end
    _up = send({ action = 'whip:hello' })
    return _up
end

--- Close the loading screen now. Safe to call twice, and when there is none.
function LoadScreen.close()
    if _up == false then return end
    _up = false
    ShutdownLoadingScreenNui()
end

--- Hand the screen over to the game's picture (cam) or to black (nil). show() runs just before the loading screen
--- goes, also when there is none. Yields.
---@param cam table|nil  { x, y, z, rotX, rotY, rotZ, fov }: the camera on the game's screen
---@param show fun()|nil
function LoadScreen.handOver(cam, show)
    if not LoadScreen.isUp() then
        if show then show() end
        return
    end
    if cam then
        send({ action = 'whip:land', cam = cam, flyMs = HANDOVER.flyMs, holdMs = HANDOVER.holdMs, fadeMs = HANDOVER.fadeMs })
        Wait(HANDOVER.flyMs + HANDOVER.holdMs + HANDOVER.fadeMs + LAG_MS)
    else
        -- Black under it first, so nothing shows as it goes. Bounded, as Curtain.GiveToGame's wait.
        DoScreenFadeOut(0)
        local frames = 0
        while not IsScreenFadedOut() and frames < 10 do
            Wait(0); frames = frames + 1
        end
        send({ action = 'whip:black', fadeMs = HANDOVER.blackMs })
        Wait(HANDOVER.blackMs + LAG_MS)
    end
    if show then show() end
    Wait(SWAP_MS)
    LoadScreen.close()
end

-- whip_core stopping while the loading screen is up (a restart mid-join): nothing else would take it away.
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() and _up then ShutdownLoadingScreenNui() end
end)
