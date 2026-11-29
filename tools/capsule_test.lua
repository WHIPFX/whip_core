-- /capsuletest <case>: the hint capsule's layouts one at a time, driven through the real UI calls, to check them in
-- game. Developer mode only. Temporary, for the hint capsule work: take it out, with its manifest line, before merging.

local SERVER = 'Deliver the package to Vespucci Beach'
local LONG   = 'Pißwasser Lager, Special Reserve Bottle (Limited Edition)'
local SHOW_MS = 8000
local LONG_MS = 16000   -- the cases with an item stream: about fifteen seconds of reel, and a little after

local run = 0   -- a new case's run; an older one's clean-up leaves it alone

--- An item notice, as server/item_notices.lua sends one.
local function item(key, amount, added, name)
    local def = Config.Items[key]
    TriggerEvent('whip_core:client:itemNotice', {
        item = key, name = name or (def and def.name) or key, amount = amount, added = added ~= false,
    })
end

--- Placing's own controls (client/placing.lua), keys and pad buttons as the player has them.
--- Six items at once, as a shop or a stash might hand them over: the reel takes them in turn.
local function itemStream()
    item('lockpick', 1, false)
    item('food', 2)
    item('drink', 1)
    item('bandage', 3, false)
    item('cash', 250)
    item('lockpick', 2)
end

local function mode()
    UI.ShowText(WhipAcceptHint() .. ' Place Burger  |  ' .. WhipKeyHint('Scroll', { 'lt', 'rt' }) .. ' Rotate  |  '
        .. WhipCancelHint() .. ' Cancel', { icon = 'place' })
end
local function server() TriggerEvent('whip_core:client:playerText', SERVER, 'bottom', nil, { left = 151000, total = 240000 }) end
local function hotbar() SendNUIMessage({ action = 'holdHotbar' }) end
local function bar(label, ms, opts) CreateThread(function() UI.Progress(label, ms or SHOW_MS, opts or {}) end) end

local function clear()
    UI.CancelProgress()
    UI.HideText()
    TriggerEvent('whip_core:client:playerText', false)
    SendNUIMessage({ action = 'releaseHotbar' })
end

--- Take this run's things down after `ms`, unless another case has started since.
local function clearAfter(ms)
    local mine = run
    SetTimeout(ms or SHOW_MS, function()
        if run == mine then clear() end
    end)
end

local CASES = {
    { 'mode',       'a mode\'s controls alone',                        function() mode() clearAfter() end },
    { 'bar',        'a timed action alone',                            function() bar('Picking the lock') end },
    { 'server',     'the server\'s text with its countdown',           function() server() clearAfter() end },
    { 'items',      'three items in a row: the reel',                  function() item('food', 2) item('drink', 1) item('bandage', 3, false) end },
    { 'merge',      'the same item five times: the count bumps, its time starts again', function()
        for i = 0, 4 do
            SetTimeout(i * 700, function() item('food', i + 1) end)
        end
    end },
    { 'long',       'an item with a long name: hold, scroll, hold',    function() item('drink', 1, true, LONG) end },
    { 'fail',       'a timed action knocked down, beside a mode',      function()
        mode()
        bar('Drinking water', 6000, { item = 'drink' })
        SetTimeout(2000, function() UI.Interrupt('You were knocked down') end)
        clearAfter(6000)
    end },
    { 'modefail',   'a mode stopped',                                  function()
        mode()
        SetTimeout(1500, function()
            UI.ShowInterrupted('You fell over', 'Placing Burger')
            UI.HideText()
        end)
    end },
    { 'barmode',    'a timed action and a mode: one row',              function() mode() bar('Picking the lock') clearAfter() end },
    { 'modeserver', 'a mode and the server\'s text: one row',          function() mode() server() clearAfter() end },
    { 'three',      'the server\'s text, items rolling, the hotbar: 2 + 1', function()
        server() hotbar()
        SetTimeout(400, itemStream)
        clearAfter(LONG_MS)
    end },
    { 'four',       'a bar, the server\'s text, items rolling, the hotbar: 2 x 2', function()
        server() bar('Picking the lock', LONG_MS) hotbar()
        SetTimeout(400, itemStream)
        clearAfter(LONG_MS)
    end },
    { 'all',        'everything, items rolling: 3 + 2',                function()
        mode() server() bar('Picking the lock', LONG_MS) hotbar()
        SetTimeout(400, itemStream)
        clearAfter(LONG_MS)
    end },
    { 'collapse',   'four, then the item and hotbar go: one row 2 s later', function()
        server() bar('Picking the lock', 10000) hotbar()
        SetTimeout(400, function() item('lockpick', 1, false) end)
        SetTimeout(2500, function() SendNUIMessage({ action = 'releaseHotbar' }) end)
        clearAfter(10000)
    end },
    { 'top',        'text at the top, items at the bottom',            function()
        UI.ShowText('Waiting for the other players', 'top')
        item('food', 2) item('drink', 1)
        clearAfter()
    end },
    { 'clear',      'take everything down',                            function() clear() end },
}

DevCommand('capsuletest', function(_, args)
    local name = args[1] and args[1]:lower()
    for _, c in ipairs(CASES) do
        if c[1] == name then
            run = run + 1
            local mine = run
            CreateThread(function()
                clear()
                -- A bar from the last case answers its cancel first, or the next bar is refused as busy.
                local since = GetGameTimer()
                while UI.IsProgressActive() and GetGameTimer() - since < 2000 do Wait(50) end
                if run == mine then c[3]() end
            end)
            return
        end
    end
    print('[whip_core] /capsuletest <case>:')
    for _, c in ipairs(CASES) do print(('  %-11s %s'):format(c[1], c[2])) end
    UI.Notify('/capsuletest <case>: the cases are listed in F8', 'info')
end)
