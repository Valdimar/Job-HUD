--[[
    Job-HUD: the pet column, to the right of the grid. PetHUD 0.3 folded into Job-HUD.

    PetHUD's own modules do the work, unchanged apart from where they draw: pet_state (finds the pet
    from the pet packets, HP / MP / TP, TP per second, its target and actions, effects on it,
    burden), pet_jobs (PUP maneuvers and oil, Ready charges), pet_drg (the wyvern's breath,
    Restoring Breath's target, Steady Wing's Stoneskin), pet_data (game data) and
    pet_view (turns that into rows and draws them). This file wires them to Job-HUD: its events,
    its settings (settings.pet), its commands (//jhud pet ...).

    PetHUD's recast cells are left out: Job-HUD's grid already shows the pet abilities.
]]

local S = require('pet_state')
local J = require('pet_jobs')
local V = require('pet_view')
local D = require('pet_data')
local R = require('pet_drg')

local P = {}

-- PetHUD's settings, under settings.pet.
P.defaults = {
    enabled = true,          -- the pet column at all
    width = 250,             -- its width (Lua units in the nui window)
    text_width = 34,         -- its width in characters (text version)
    line = 16, gauge_h = 7, gauge_right = 84,
    show = { target = true, action = true, effects = true, job = true, recasts = false, tprate = true,
             burden = true, idle_line = false },
    show_without_pet = true, -- on pet jobs with no pet out: 'No pet out'
    far = 20, action_seconds = 30, effect_ttl = 300, charge_seconds = 30,
    recasts = { BST = '', DRG = '', SMN = '', PUP = '', GEO = '' },
    hooks = { cast = '', ws = '', done = '', new = '', gone = '' },
    drg = { empathy = 5, link_feet = 'auto', wing_seconds = 300, breath = true, restoring = true, buffs = true },
}

local settings, msg, save_fn, dirty_fn
local test = false

local function cfg() return settings and settings.pet end

local function fill(cmd, info) return (cmd:gsub('{(%w+)}', function(k) return tostring(info[k] or '') end)) end

function P.setup(s, say, save, dirty)
    settings, msg, save_fn, dirty_fn = s, say, save, dirty
    settings.pet = settings.pet or {}
    S.drg = R
    S.settings = settings.pet
    S.hook = function(event, info)
        local c = cfg() and cfg().hooks and cfg().hooks[event]
        if c and c ~= '' then windower.send_command(fill(c, info)) end
        if dirty_fn then dirty_fn() end
    end
    S.debug = nil
end

-- Show the column? On a pet job, or whenever a pet is out.
function P.active()
    local c = cfg()
    if not c or c.enabled == false then return false end
    if S.pet or test then return true end
    local p = windower.ffxi.get_player()
    return c.show_without_pet ~= false and p and D.PET_JOBS[p.main_job] or false
end

local function model()
    local p = windower.ffxi.get_player()
    if not p then return nil end
    S.settings = cfg()
    local ctx = { S = S, settings = cfg(), player = p, now = S.now(), commas = V.commas, steady = P.steady }
    return V.model(ctx)
end

-- nui: draw into Job-HUD's layer builder.
function P.draw(b, x, y, w, h, metrics)
    if not P.active() then return end
    V.metrics = metrics and { moji = metrics.moji } or V.metrics
    local m = model()
    if m then V.draw_into(b, m, cfg(), x, y, w, h) end
end

-- Text version: the column as colour-coded lines.
function P.text()
    if not P.active() then return nil end
    local m = model()
    return m and V.text(m, cfg()) or nil
end

------------------------------------------------------------------------------------------
-- Events (PetHUD's)
------------------------------------------------------------------------------------------

local tick_t = 0
windower.register_event('prerender', function()
    local now = os.clock()
    if now - tick_t >= 0.2 then
        tick_t = now
        if settings and not test then S.tick() end
    end
end)

windower.register_event('incoming chunk', function(id, data)
    if not settings then return end
    if id == 0x067 or id == 0x068 then
        if not test then S.on_pet_status(id, data) end
    elseif id == 0x044 then
        S.on_job_info(data)
    elseif id == 0x029 then
        if not test then S.on_action_message(data) end
    elseif id == 0x063 then
        R.on_buffs(data, S)
    end
end)

windower.register_event('action', function(act)
    if settings and not test then S.on_action(act) end
    -- Your Spirit Link (job ability, category 6): its "status parameters" boost is the full one.
    if settings and act and act.category == 6 then
        local p = windower.ffxi.get_player()
        local ja = require('resources').job_abilities[act.param]
        if p and act.actor_id == p.id and ja and ja.en == 'Spirit Link' then S.link_at = os.clock() end
    end
end)

windower.register_event('zone change', function() if settings then S.burden_zone() S.params = nil end end)

-- "The status parameters of <wyvern> have increased." counts up (max 5) for that wyvern.
windower.register_event('incoming text', function(original)
    if not settings or not original then return end
    local plain = original:gsub('\30.', ''):gsub('\31.', ''):gsub('\127.', '')
    local name = plain:match('The status parameters of (.-) have increased')
    if not name then return end
    local pet = S.pet
    if not (pet and pet.kind == 'wyvern') then return end
    if name ~= pet.name then return end
    if not S.params or S.params.id ~= pet.id then S.params = { id = pet.id, n = 0 } end
    -- Job-HUD 5.3: from Spirit Link (within a few seconds of yours) it's one message and the
    -- stats go straight to the max, so it counts as 5/5. Otherwise each message is one more.
    if S.link_at and os.clock() - S.link_at < 5 then
        S.params.n = 5
        S.link_at = nil
    else
        S.params.n = math.min(5, S.params.n + 1)
    end
    if dirty_fn then dirty_fn() end
end)
windower.register_event('job change', function() if settings then S.clear('job change') end end)
windower.register_event('login', function() if settings then S.read_mjob() end end)
windower.register_event('logout', function() if settings then S.clear('logout') end end)

function P.start()
    if windower.ffxi.get_player() then S.read_mjob() S.tick() end
end

------------------------------------------------------------------------------------------
-- Commands: //jhud pet ...
------------------------------------------------------------------------------------------

local function onoff(v, cur)
    if v == 'on' then return true elseif v == 'off' then return false end
    return not cur
end

local function test_on()
    test = true
    local now = S.now()
    S.pet = { index = -1, id = -1, name = 'Drille', kind = 'automaton', hpp = 82, hp = 2921, hp_max = 3562,
              mpp = 64, mp = 412, mp_max = 644, tp = 740, dist = 3.4, since = now, target_id = nil, engaged = true }
    S.pup.head, S.pup.frame = 8194, 8226
    S.tp_samples = { { t = now - 8, v = 420 }, { t = now, v = 740 } }
    S.casting = { verb = 'Casting', name = 'Cure IV', target = 'You', t = now, kind = 'heal' }
    S.effects = { [4] = { id = 4, start = now, ends = now + 83, enemy = true },
                  [13] = { id = 13, start = now, enemy = true },
                  [33] = { id = 33, start = now, ends = now + 140, enemy = false } }
    msg('Pet column: a pretend automaton. //jhud pet test off when done.')
end

local function test_off()
    if test then test = false S.pet = nil S.clear('test off') end
end

P.HELP = {
    'pet [on|off]                the pet column, right of the grid (pet jobs, or a pet out)',
    'pet part <name> [on|off]    target action effects job tprate burden idle_line',
    'pet nopet [on|off]          on pet jobs with no pet out: show "No pet out"',
    'pet hook <cast|ws|done|new|gone> <command|off>   e.g. pet hook cast gs c petcast {kind}',
    'pet charge <s> | pet far <yalms> | pet width <n> | pet test [on|off] | pet debug',
    'pet drg breath|restoring|buffs on|off | wing <s>   (buffs: the Steady Wing Stoneskin line)',
}

function P.command(args)
    local c = cfg()
    local a1 = args[1] and args[1]:lower()
    local a2 = args[2] and args[2]:lower()
    if a1 == nil or a1 == 'on' or a1 == 'off' then
        c.enabled = onoff(a1, c.enabled ~= false)
        msg('Pet column ' .. (c.enabled and 'on (pet jobs, or whenever a pet is out).' or 'off.'))
    elseif a1 == 'part' and a2 then
        if c.show[a2] == nil or a2 == 'recasts' then msg('Parts: target action effects job tprate burden idle_line') return end
        c.show[a2] = onoff(args[3] and args[3]:lower(), c.show[a2])
        msg('Pet ' .. a2 .. (c.show[a2] and ' on' or ' off'))
    elseif a1 == 'nopet' then
        c.show_without_pet = onoff(a2, c.show_without_pet)
        msg('With no pet out: ' .. (c.show_without_pet and 'shown on pet jobs' or 'hidden'))
    elseif a1 == 'hook' and a2 and c.hooks[a2] ~= nil then
        local rest = table.concat(args, ' ', 3)
        if rest == '' then msg(a2 .. ': ' .. (c.hooks[a2] ~= '' and c.hooks[a2] or '(none)')) return end
        c.hooks[a2] = (rest:lower() == 'off') and '' or rest
        msg('On ' .. a2 .. ': ' .. (c.hooks[a2] ~= '' and c.hooks[a2] or '(nothing)'))
    elseif a1 == 'charge' and tonumber(args[2]) then
        c.charge_seconds = math.max(5, math.min(60, tonumber(args[2])))
        msg('Ready charges: ' .. c.charge_seconds .. ' s each.')
    elseif a1 == 'far' and tonumber(args[2]) then
        c.far = tonumber(args[2])
    elseif a1 == 'width' and tonumber(args[2]) then
        c.width = math.max(180, math.min(400, tonumber(args[2])))
        msg('Pet column ' .. c.width .. ' wide.')
    elseif a1 == 'test' then
        if a2 == 'off' or (a2 == nil and test) then test_off() else test_on() end
    elseif a1 == 'debug' then
        if S.debug then S.debug = nil msg('Pet debug off.')
        else S.debug = function(s) windower.add_to_chat(8, '[Job-HUD] pet: ' .. s) end msg('Pet debug on.') end
    elseif a1 == 'drg' then
        local d = c.drg
        local v = args[3] and args[3]:lower()
        if a2 == 'empathy' and tonumber(v) then d.empathy = math.max(0, math.min(5, tonumber(v)))
        elseif a2 == 'feet' and (v == 'auto' or v == 'on' or v == 'off') then d.link_feet = v
        elseif a2 == 'breath' or a2 == 'restoring' or a2 == 'buffs' then d[a2] = onoff(v, d[a2])
        elseif a2 == 'wing' and tonumber(v) then d.wing_seconds = tonumber(v)
        elseif a2 then msg('pet drg breath|restoring|buffs on|off | wing <seconds>') return end
        msg(('DRG: breath %s, restoring %s, Steady Wing line %s'):format(
            tostring(d.breath), tostring(d.restoring), tostring(d.buffs)))
    else
        for _, l in ipairs(P.HELP) do msg('  ' .. l) end
        return
    end
    if save_fn then save_fn() end
    if dirty_fn then dirty_fn() end
end

return P
