-- pet_state.lua: everything PetHUD knows about your pet, kept up to date from packets.
--
-- Pet discovery and the pet status packets follow PetTP (SnickySnacks); the automaton's exact
-- HP / MP and its head and frame come from the PUP job packet, as in Pup-Hud (Aragan); pet casts
-- are read from the action packet the way PetSchool (Banggugyangu) does; the automaton's burden
-- follows autocontrol's burden.lua (Ricky Gall, Nifim; BSD).

local D = require('pet_data')
local res = require('resources')

local S = {
    pet = nil,          -- {id, index, name, kind, hpp, mpp, tp, hp, hp_max, mp, mp_max, target_id, dist, since}
    effects = {},       -- buff id -> {id, start, ends, enemy}
    casting = nil,      -- {verb, name, target, t, kind}
    last = nil,         -- {name, target, amount, how, t}
    pup = {},           -- {name, head, frame, hp, hp_max, mp, mp_max}
    geo_spell = nil,    -- last Geo- spell you cast
    burden = {},        -- element -> heat
    threshold = 30,
    decay_rate = 1,
    decay_t = 0,
    tp_samples = {},
    hp_samples = {},
    missing_since = nil,
    hook = nil,         -- function(event, info), set by PetHUD.lua (PetSchool-style commands)
    drg = nil,          -- pet_drg, set by PetHUD.lua
    settings = nil,
    breath = nil,       -- the wyvern's last breath: {name, target, amount, how, t}
    debug = nil,        -- function(text)
}

S.now = os.clock

for _, e in ipairs(D.ELEMENTS) do S.burden[e] = 0 end

-- Packet helpers (offsets as in Windower's packets/fields.lua, 0-based) -----------------------

local function u8(d, o) return d:byte(o + 1) or 0 end
local function u16(d, o)
    local a, b = d:byte(o + 1, o + 2)
    return (a or 0) + (b or 0) * 256
end
local function u32(d, o)
    local a, b, c, e = d:byte(o + 1, o + 4)
    return (a or 0) + (b or 0) * 256 + (c or 0) * 65536 + (e or 0) * 16777216
end
local function cstr(d, o, max)
    local s = d:sub(o + 1, o + max)
    local z = s:find('\0', 1, true)
    if z then s = s:sub(1, z - 1) end
    return s
end
S.u8, S.u16, S.u32, S.cstr = u8, u16, u32, cstr

local function rname(t, id)
    local e = t and id and t[id]
    return e and (e.en or e.name) or nil
end
S.rname = rname

local function say(text) if S.debug then S.debug(text) end end

-- Who is who --------------------------------------------------------------------------------

local function player() return windower.ffxi.get_player() end

local function kind_of(name)
    local p = player()
    local main = p and p.main_job or ''
    local sub = p and p.sub_job or ''
    if name == 'Luopan' then return 'luopan' end
    if D.AVATARS[name] then return 'avatar' end
    if (main == 'PUP' or sub == 'PUP') and (S.pup.name == name or main == 'PUP') then return 'automaton' end
    if main == 'DRG' then return 'wyvern' end
    return 'beast'
end

local function mob_name(id)
    if not id or id == 0 then return nil end
    local p = player()
    if p and p.id == id then return 'You' end
    local m = windower.ffxi.get_mob_by_id(id)
    return m and m.name or nil
end
S.mob_name = mob_name

-- Allies: you, your pet, your party and alliance (trusts included). Everything else that lands
-- a status on your pet is treated as an enemy.
local function is_ally(actor)
    local p = player()
    if not actor or (p and actor == p.id) or (S.pet and actor == S.pet.id) then return true end
    local party = windower.ffxi.get_party() or {}
    for _, m in pairs(party) do
        if type(m) == 'table' and m.mob and m.mob.id == actor then return true end
    end
    local m = windower.ffxi.get_mob_by_id(actor)
    if m and not m.is_npc then return true end    -- another player
    return false
end

-- The pet itself ----------------------------------------------------------------------------

local function reset_tracking()
    S.effects = {}
    S.casting = nil
    S.last = nil
    S.breath, S.attack_breath, S.heal_breath = nil, nil, nil
    if S.drg then S.drg.clear() end
    S.tp_samples = {}
    S.hp_samples = {}
end

function S.clear(why)
    if S.pet then
        say('pet gone (' .. tostring(why) .. ')')
        if S.hook then S.hook('gone', {pet = S.pet.name}) end
    end
    S.pet = nil
    S.missing_since = nil
    reset_tracking()
end

local function adopt(index, id, name)
    if S.pet and S.pet.index == index then
        if id and id ~= 0 then S.pet.id = id end
        if name and name ~= '' and S.pet.name ~= name then
            S.pet.name = name
            S.pet.kind = kind_of(name)
        end
        return S.pet
    end
    reset_tracking()
    S.pet = {index = index, id = id, name = name or '', since = S.now()}
    S.pet.kind = kind_of(S.pet.name)
    if S.pet.kind == 'automaton' then
        S.pet.hp, S.pet.hp_max = S.pup.hp, S.pup.hp_max
        S.pet.mp, S.pet.mp_max = S.pup.mp, S.pup.mp_max
    end
    say('pet: ' .. tostring(name) .. ' (' .. S.pet.kind .. ', index ' .. tostring(index) .. ')')
    if S.hook then S.hook('new', {pet = S.pet.name, kind = S.pet.kind}) end
    return S.pet
end

local function sample(list, value, keep)
    local t = S.now()
    list[#list + 1] = {t = t, v = value}
    while #list > 1 and t - list[1].t > keep do table.remove(list, 1) end
end

local function set_tp(tp)
    local pet = S.pet
    local prev = pet.tp
    pet.tp = tp
    if prev and tp < prev - 50 then S.tp_samples = {} end    -- a TP move: start over
    sample(S.tp_samples, tp, 12)
end

local function set_hpp(hpp)
    local pet = S.pet
    if pet.hpp ~= hpp then
        pet.hpp = hpp
        if pet.hp_max and pet.hp_max > 0 then pet.hp = math.floor(hpp * pet.hp_max / 100 + 0.5) end
        if pet.kind == 'luopan' then sample(S.hp_samples, hpp, 30) end
    end
end

-- TP gained per second over the last ten seconds or so (Pup-Hud's TP/s, measured to now, so it
-- falls back towards zero while nothing arrives).
function S.tp_rate()
    local s = S.tp_samples
    if #s < 2 then return nil end
    local span = S.now() - s[1].t
    if span < 3 then return nil end
    local r = (s[#s].v - s[1].v) / span
    return r > 0 and r or 0
end

-- Seconds until a luopan runs out of HP, from how fast it has been losing it.
function S.luopan_left()
    local s = S.hp_samples
    if #s < 2 or not S.pet or not S.pet.hpp then return nil end
    local span = s[#s].t - s[1].t
    local lost = s[1].v - s[#s].v
    if span < 4 or lost <= 0 then return nil end
    return S.pet.hpp / (lost / span)
end

-- 0x067 (type 4) and 0x068: your pet's HP%, MP%, TP and target.
function S.on_pet_status(id, data)
    local mtype = u16(data, 0x04) % 64
    if id == 0x067 and mtype == 3 then
        local p = player()
        if p and u16(data, 0x0C) == p.index then S.pending_index = u16(data, 0x06) end
        return
    end
    if mtype ~= 4 then return end
    local p = player()
    if not p or u16(data, 0x06) ~= p.index then return end
    local index = u16(data, 0x0C)
    if index == 0 then
        S.clear('status packet')
        return
    end
    local name = #data > 0x18 and cstr(data, 0x18, 16) or nil
    local pet = adopt(index, S.pet and S.pet.index == index and S.pet.id or nil, name)
    set_hpp(u8(data, 0x0E))
    pet.mpp = u8(data, 0x0F)
    set_tp(u32(data, 0x10))
    if id == 0x068 then
        local t = u32(data, 0x14)
        pet.target_id = t ~= 0 and t or nil
    end
    pet.status_t = S.now()
    S.missing_since = nil
end

-- 0x044 (PUP): the automaton's name, head, frame and its exact HP / MP.
function S.on_job_info(data)
    if u8(data, 0x04) ~= 18 then return end
    local pup = S.pup
    pup.head = 8192 + u8(data, 0x08)
    pup.frame = 8192 + u8(data, 0x09)
    pup.name = cstr(data, 0x58, 16)
    pup.hp, pup.hp_max = u16(data, 0x68), u16(data, 0x6A)
    pup.mp, pup.mp_max = u16(data, 0x6C), u16(data, 0x6E)
    local pet = S.pet
    if pet and (pet.kind == 'automaton' or pet.name == pup.name) then
        pet.kind = 'automaton'
        pet.hp, pet.hp_max, pet.mp, pet.mp_max = pup.hp, pup.hp_max, pup.mp, pup.mp_max
        if pup.hp_max > 0 then pet.hpp = math.floor(100 * pup.hp / pup.hp_max) end
        if pup.mp_max > 0 then pet.mpp = math.floor(100 * pup.mp / pup.mp_max) end
    end
end

-- From the job data API, for when the addon loads with the automaton already out.
function S.read_mjob()
    local ok, m = pcall(windower.ffxi.get_mjob_data)
    if ok and type(m) == 'table' then
        if m.head and m.head > 0 then S.pup.head = m.head < 8192 and m.head + 8192 or m.head end
        if m.frame and m.frame > 0 then S.pup.frame = m.frame < 8192 and m.frame + 8192 or m.frame end
        if type(m.name) == 'string' and m.name ~= '' then S.pup.name = m.name end
        return m
    end
end

-- Status effects on the pet -----------------------------------------------------------------

local function add_effect(buff, actor, duration)
    if not buff or buff <= 0 or buff == 255 then return end
    local t = S.now()
    local e = {id = buff, start = t, ends = (duration and duration > 0) and t + duration or nil,
               enemy = not is_ally(actor)}
    if S.drg and S.pet and S.pet.kind == 'wyvern' and not e.enemy then S.drg.claim(e, S) end
    S.effects[buff] = e
end

function S.effect_list(ttl)
    local t = S.now()
    local out = {}
    for id, e in pairs(S.effects) do
        if (e.ends and e.ends < t) or (not e.ends and t - e.start > (ttl or 300)) then
            S.effects[id] = nil
        else
            out[#out + 1] = e
        end
    end
    table.sort(out, function(a, b)
        if a.enemy ~= b.enemy then return a.enemy end
        return a.start < b.start
    end)
    return out
end

-- 0x029: wears off, or the pet died.
function S.on_action_message(data)
    if not S.pet or not S.pet.id then return end
    local target = u32(data, 0x08)
    if target ~= S.pet.id then return end
    local msg = u16(data, 0x18) % 32768
    local param = u32(data, 0x0C)
    if D.DEATH[msg] then
        S.clear('defeated')
    elseif D.WEAR[msg] then
        S.effects[param] = nil
        if S.drg then S.drg.worn(param) end
    elseif D.GAIN[msg] then
        add_effect(param, u32(data, 0x04))
    end
end

-- Actions -----------------------------------------------------------------------------------

local function action_name(cat, id)
    if cat == D.CAT.spell or cat == D.CAT.cast_start then return rname(res.spells, id) end
    if cat == D.CAT.ws then return rname(res.weapon_skills, id) end
    if cat == D.CAT.ja then return rname(res.job_abilities, id) end
    if cat == D.CAT.pet_tp then
        return rname(res.job_abilities, id) or rname(res.monster_abilities, id)
    end
    if cat == D.CAT.mob_tp or cat == D.CAT.ws_start then
        return rname(res.monster_abilities, id) or rname(res.weapon_skills, id) or rname(res.job_abilities, id)
    end
    if cat == D.CAT.item then return rname(res.items, id) end
    return nil
end
S.action_name = action_name

-- PetSchool's rule: a spell aimed at a monster is a nuke, anything else a heal / buff.
local function cast_kind(target_id)
    local m = target_id and windower.ffxi.get_mob_by_id(target_id)
    if m and m.is_npc and not is_ally(target_id) then return 'nuke' end
    return 'heal'
end

local function pet_acts(act)
    local cat = act.category
    local t1 = act.targets and act.targets[1]
    local a1 = t1 and t1.actions and t1.actions[1]
    local now = S.now()
    if cat == D.CAT.cast_start or cat == D.CAT.ws_start then
        if act.param == D.INTERRUPTED then
            if S.casting then
                S.last = {name = S.casting.name, target = S.casting.target, how = 'interrupted', t = now}
            end
            S.casting = nil
            if S.hook then S.hook('done', {interrupted = true}) end
            return
        end
        local id = a1 and a1.param
        local name = action_name(cat, id) or (cat == D.CAT.cast_start and 'a spell' or 'a TP move')
        local tname = t1 and mob_name(t1.id) or ''
        local kind = cat == D.CAT.cast_start and cast_kind(t1 and t1.id) or 'ws'
        S.casting = {verb = cat == D.CAT.cast_start and 'Casting' or 'Readying', name = name,
                     target = tname, t = now, kind = kind}
        if S.hook then
            S.hook(cat == D.CAT.cast_start and 'cast' or 'ws',
                   {spell = name, target = tname, kind = kind, pet = S.pet.name})
        end
        return
    end
    if cat == D.CAT.melee or cat == D.CAT.ranged then
        S.pet.swings = (S.pet.swings or 0) + 1
        return
    end
    local name = action_name(cat, act.param)
    if not name then
        say(string.format('pet action: category %d, id %s (no name)', cat, tostring(act.param)))
        return
    end
    local amount, how
    if a1 then
        if D.DAMAGE[a1.message] then amount, how = a1.param, 'damage'
        elseif D.HEAL[a1.message] then amount, how = a1.param, 'heal'
        elseif D.MISS[a1.message] then how = 'miss' end
    end
    local extra = act.targets and #act.targets > 1 and (' +' .. (#act.targets - 1)) or ''
    S.last = {name = name, target = (t1 and mob_name(t1.id) or '') .. extra, amount = amount, how = how, t = now}
    say(string.format('pet action: category %d, id %s -> %s', cat, tostring(act.param), name))
    if S.pet.kind == 'wyvern' and S.drg and S.drg.is_breath(name) then
        S.breath = S.last
        -- Kept apart (Job-HUD 4.6): the last attack breath, and the last healing / removal one.
        if S.last.how == 'heal' or name:find('^Healing Breath') or name:sub(1, 7) == 'Remove ' then
            S.heal_breath = S.last
        else
            S.attack_breath = S.last
        end
    end
    local was = S.casting
    S.casting = nil
    if was and S.hook then S.hook('done', {spell = name, kind = was.kind, pet = S.pet.name}) end
end

local function player_acts(act, p)
    local cat = act.category
    if cat == D.CAT.ja then
        local what = D.BURDEN_ACTIONS[act.param]
        if what then S.burden_update(what) end
        if S.drg and S.settings then S.drg.on_player_ja(act.param, S.settings, S) end
    elseif cat == D.CAT.spell then
        local n = rname(res.spells, act.param)
        if n and n:sub(1, 4) == 'Geo-' then S.geo_spell = n end
    end
end

function S.on_action(act)
    if not act then return end
    local p = player()
    if p and act.actor_id == p.id then player_acts(act, p) end
    local pet = S.pet
    if not pet or not pet.id then return end
    if act.actor_id == pet.id then pet_acts(act) end
    for _, t in ipairs(act.targets or {}) do
        if t.id == pet.id then
            for _, a in ipairs(t.actions or {}) do
                if D.GAIN[a.message] then
                    local dur
                    if act.category == D.CAT.spell then
                        local sp = res.spells[act.param]
                        dur = sp and sp.duration
                    end
                    add_effect(a.param, act.actor_id, dur)
                elseif D.WEAR[a.message] then
                    S.effects[a.param] = nil
                    if S.drg then S.drg.worn(a.param) end
                end
                if a.has_add_effect and D.ADD_GAIN[a.add_effect_message] then
                    add_effect(a.add_effect_param, act.actor_id)
                end
                if D.DEATH[a.message] then S.clear('defeated') return end
            end
        end
    end
end

-- Automaton burden (autocontrol's model) ------------------------------------------------------

local function has_heatsink()
    local m = S.read_mjob()
    for _, id in pairs(m and m.attachments or {}) do
        if id == D.HEATSINK then return true end
    end
    return false
end

local function water_maneuvers()
    local n = 0
    for _, b in ipairs((player() or {}).buffs or {}) do if b == 305 then n = n + 1 end end
    return n
end

local function gear_threshold()
    local t = 30
    local items = windower.ffxi.get_items() or {}
    local eq = items.equipment or {}
    for slot, index in pairs(eq) do
        if type(slot) == 'string' and not slot:find('_bag') and type(index) == 'number' and index > 0 then
            local bag = eq[slot .. '_bag']
            local it = bag and windower.ffxi.get_items(bag, index)
            if it and D.THRESHOLD_GEAR[it.id] then t = t + D.THRESHOLD_GEAR[it.id] end
        end
    end
    return t
end

function S.burden_update(what)
    local b = S.burden
    if what == 'activate' then
        S.decay_rate = has_heatsink() and ({[0] = 2, 4, 5, 6})[math.min(water_maneuvers(), 3)] or 1
        for k in pairs(b) do b[k] = 15 end
    elseif what == 'deactivate' then
        for k in pairs(b) do b[k] = 0 end
    elseif what == 'cooldown' then
        for k in pairs(b) do b[k] = b[k] / 2 end
    elseif b[what] then
        b[what] = b[what] + 15
        S.threshold = gear_threshold()
    end
    S.decay_t = S.now()
end

local function burden_decay()
    local t = S.now()
    if S.decay_t == 0 then S.decay_t = t end
    while t - S.decay_t >= 3 do
        S.decay_t = S.decay_t + 3
        for k, v in pairs(S.burden) do S.burden[k] = math.max(0, v - S.decay_rate) end
    end
end

function S.burden_zone()
    for k in pairs(S.burden) do S.burden[k] = 15 end
end

-- Polling -----------------------------------------------------------------------------------

-- A trust (an NPC in your party), not a pet.
local function is_trust(mob)
    if mob.spawn_type == 14 then return true end
    local party = windower.ffxi.get_party() or {}
    for _, key in ipairs({'p1', 'p2', 'p3', 'p4', 'p5'}) do
        local m = party[key]
        if m and m.mob and m.mob.id == mob.id then return true end
    end
    return false
end

function S.tick()
    local p = player()
    if not p then return end
    burden_decay()
    local mob = windower.ffxi.get_mob_by_target('pet')
    if not mob and S.pending_index then
        mob = windower.ffxi.get_mob_by_index(S.pending_index)
        -- Job-HUD 5.2: a trust coming out sends the same "owned by you" packet as a pet, so it
        -- showed as your pet for a moment. Trusts are party members (spawn type 14): skip them.
        if mob and is_trust(mob) then mob, S.pending_index = nil, nil end
    end
    if mob and (mob.hpp or 0) > 0 then
        S.pending_index = nil
        local pet = adopt(mob.index, mob.id, mob.name)
        -- HP% from the game's own copy of the pet too (kept up to date by the NPC update packet,
        -- 0x00E, as PetTP also reads it): the pet status packets (0x067 / 0x068) don't come with
        -- every HP change, so relying on them alone left the HP stuck (e.g. at 100%). Whichever
        -- source changed last wins: a new value here is taken, an unchanged one leaves the
        -- status packet's.
        if not pet.hpp then pet.hpp = mob.hpp end
        if pet.mob_hpp ~= mob.hpp then
            pet.mob_hpp = mob.hpp
            set_hpp(mob.hpp)
        end
        pet.dist = mob.distance and math.sqrt(mob.distance) or nil
        pet.x, pet.y = mob.x, mob.y
        pet.engaged = mob.status == 1
        if not pet.status_t and mob.target_index and mob.target_index > 0 then
            local tm = windower.ffxi.get_mob_by_index(mob.target_index)
            pet.target_id = tm and tm.id or nil
        end
        S.missing_since = nil
    elseif S.pet then
        S.missing_since = S.missing_since or S.now()
        if S.now() - S.missing_since > 3 then S.clear('not found') end
    end
end

return S
