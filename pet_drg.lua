-- pet_drg.lua: the wyvern. Its last breath, who Restoring Breath
-- is likely to land on, and what Spirit Link and Steady Wing put on it.
--
-- The rules (BG-Wiki, checked 2026-12-17):
--   * Restoring Breath forces Healing Breath whatever the HP or support job. Range 14' from the wyvern.
--   * Who gets it: the party member with the lowest HP% (SE forums); ties go to you here.
--   * Spirit Link: Regen 90 s; with Empathy it copies up to one of your buffs per merit (5 max),
--     lasting what's left of yours, +10% per merit with Pteroslaver Greaves.
--   * Steady Wing: Stoneskin of 30% of the wyvern's max HP plus the HP it's missing.

local D = require('pet_data')
local res = require('resources')

local R = {
    buffs = {},         -- your buffs from 0x063: {{id, ends (os.time)}, ...} in screen order
    link = nil,         -- {t, list = {{id, ends, guess}}}
    wing = nil,         -- {t, ends}
    owned = nil, owned_t = -100,
}

R.SPIRIT_LINK, R.STEADY_WING = 80, 295
R.RANGE = 14
local REGEN, STONESKIN = 42, 37

local PTERO_FEET = {[27354] = true, [27355] = true, [23344] = true, [23679] = true, [24111] = true}

-- Buffs Spirit Link doesn't pass on (Reraise is known not to; the rest are yours alone).
local NO_COPY = {}
for _, id in ipairs({113, 251, 253, 256, 268, 512, 285, 254, 143, 252, 579, 249, 267, 603, 353, 354,
                     126, 503, 118, 619, 187}) do NO_COPY[id] = true end

-- 0x063 order 9: your buffs (uint16 x32 at 0x08) and their end times (uint32 x32 at 0x48, in
-- 1/60 s, wrapping every ~2.27 years; the wrap is picked to land nearest to now).
local WRAP = 4294967296 / 60
function R.on_buffs(data, S)
    if S.u16(data, 0x04) ~= 9 then return end
    local now = os.time()
    local list = {}
    for i = 0, 31 do
        local id = S.u16(data, 0x08 + i * 2)
        if id ~= 0 and id ~= 255 and id ~= 0xFFFF then
            local ts = S.u32(data, 0x48 + i * 4)
            local base = 1009810800 + ts / 60
            local k = math.floor((now - base) / WRAP + 0.5)
            local ends = base + k * WRAP
            list[#list + 1] = {id = id, ends = (ends > now and ends - now < 86400) and ends or nil}
        end
    end
    R.buffs = list
end

-- Gear you own (inventory and wardrobes), looked at every 30 s.
local BAGS = {0, 8, 10, 11, 12, 13, 14, 15, 16}
local function owned()
    if os.clock() - R.owned_t < 30 and R.owned then return R.owned end
    R.owned_t = os.clock()
    local o = {feet = false}
    for _, bag in ipairs(BAGS) do
        local items = windower.ffxi.get_items(bag)
        for _, it in ipairs(type(items) == 'table' and items or {}) do
            if type(it) == 'table' then
                if PTERO_FEET[it.id] then o.feet = true end
            end
        end
    end
    R.owned = o
    return o
end

-- Your use of Spirit Link / Steady Wing (category 6, actor you).
function R.on_player_ja(param, settings, S)
    local t = S.now()
    if param == R.SPIRIT_LINK then
        local n = tonumber(settings.drg.empathy) or 5
        local bonus = 1
        local feet = settings.drg.link_feet
        if feet == 'on' or (feet == 'auto' and owned().feet) then bonus = 1 + 0.1 * n end
        local now = os.time()
        local list = {{id = REGEN, ends = t + 90}}
        local have = {}
        for _, c in ipairs(R.link and R.link.list or {}) do
            if c.id ~= REGEN and (not c.ends or c.ends > t) then list[#list + 1] = c have[c.id] = true end
        end
        local copied = 0
        for _, b in ipairs(R.buffs) do
            if copied >= n then break end
            if not NO_COPY[b.id] and not have[b.id] then
                list[#list + 1] = {id = b.id, ends = b.ends and (t + (b.ends - now) * bonus) or nil, guess = true}
                copied = copied + 1
            end
        end
        R.link = {t = t, list = list}
    elseif param == R.STEADY_WING then
        R.wing = {t = t, ends = t + (tonumber(settings.drg.wing_seconds) or 300)}
    end
end

-- Effects the game itself reports on the wyvern in the 2 s after Spirit Link / Steady Wing
-- replace the guesses.
function R.claim(effect, S)
    local t = S.now()
    if R.wing and effect.id == STONESKIN and t - R.wing.t < 2 then effect.src = 'wing' return end
    if R.link and t - R.link.t < 2 then
        effect.src = 'link'
        for i, c in ipairs(R.link.list) do
            if c.id == effect.id then table.remove(R.link.list, i) break end
        end
        for i = #R.link.list, 1, -1 do
            if R.link.list[i].guess then table.remove(R.link.list, i) end
        end
    end
end

function R.clear()
    R.link, R.wing = nil, nil
end

-- A "wears off" message for the wyvern.
function R.worn(id)
    if id == STONESKIN then R.wing = nil end
    if R.link then
        for i, c in ipairs(R.link.list) do
            if c.id == id then table.remove(R.link.list, i) break end
        end
    end
end

function R.is_breath(name)
    return name and (name:find('Breath', 1, true) or name:sub(1, 7) == 'Remove ') and true or false
end

-- Who Restoring Breath's Healing Breath goes to: the lowest HP% party member within 14' of the wyvern.
local function candidates(pet)
    local out = {}
    local party = windower.ffxi.get_party() or {}
    local me = windower.ffxi.get_player()
    for _, key in ipairs({'p0', 'p1', 'p2', 'p3', 'p4', 'p5'}) do
        local m = party[key]
        if m and m.mob and (m.hpp or 0) > 0 then
            local d
            if pet.x and m.mob.x then
                local dx, dy = m.mob.x - pet.x, m.mob.y - pet.y
                d = math.sqrt(dx * dx + dy * dy)
            end
            out[#out + 1] = {name = (me and m.mob.id == me.id) and 'You' or m.name, hpp = m.hpp,
                             dist = d, me = me and m.mob.id == me.id}
        end
    end
    return out
end

local function lowest(list, only_me)
    local best
    for _, c in ipairs(list) do
        if (not only_me or c.me) and (not c.dist or c.dist <= R.RANGE) then
            if not best or c.hpp < best.hpp or (c.hpp == best.hpp and c.me) then best = c end
        end
    end
    return best
end

local function clock(s)
    s = math.max(0, math.ceil(s))
    if s >= 3600 then return string.format('%d:%02d:%02d', s / 3600, (s % 3600) / 60, s % 60) end
    return string.format('%d:%02d', s / 60, s % 60)
end

-- Rows for the DRG part of the window, added after the pet rows. C = colours, V.tag for names.
function R.rows(rows, ctx, C, tag, text)
    local S, set, p, now = ctx.S, ctx.settings, ctx.player, ctx.now
    local pet = S.pet
    if not pet or pet.kind ~= 'wyvern' then return end

    -- Two lines each (Job-HUD 4.6): the last attack breath, then its target and damage; Restoring
    -- Breath, then who it would heal (lowest HP% within range) and their HP%.
    if set.drg.breath ~= false then
        local b = S.attack_breath
        if b then
            local r
            if b.how == 'damage' then r = {ctx.commas(b.amount or 0), C.white}
            elseif b.how == 'heal' then r = {'+' .. ctx.commas(b.amount or 0), C.green}
            elseif b.how == 'miss' then r = {'miss', C.dim} end
            rows[#rows + 1] = text({{b.name, C.cyan}})
            rows[#rows + 1] = text({{'  > ', C.dim}, {b.target ~= '' and b.target or '?', C.grey}}, r)
        else
            rows[#rows + 1] = text({{'No breath yet', C.dim}})
        end
    end

    -- Restoring Breath: the last healing breath, who it healed and how much (+HP). Before the
    -- first one, who it would heal now (lowest HP% in range) and their HP%, dimmed.
    if set.drg.restoring ~= false then
        local h = S.heal_breath
        -- (a Remove breath shows its own name; Healing Breath I-IV show as Restoring Breath)
        rows[#rows + 1] = text({{h and not h.name:find('^Healing Breath') and h.name or 'Restoring Breath', C.cyan}})
        -- the last one: who it healed and how much
        if h then
            local r
            if h.how == 'heal' then r = {'+' .. ctx.commas(h.amount or 0), C.green}
            elseif h.how == 'miss' then r = {'miss', C.dim}
            elseif h.amount then r = {ctx.commas(h.amount), C.white} end
            rows[#rows + 1] = text({{'  > ', C.dim}, {h.target ~= '' and h.target or '?', C.white}}, r)
        end
        -- always: who it would heal now (lowest HP% party member in range) and their HP%, then
        -- who would be next after them
        local list = candidates(pet)
        local target = lowest(list, false)
        if target then
            rows[#rows + 1] = text({{'  next > ', C.dim}, {target.name, C.white}},
                                   {target.hpp .. '%', target.hpp <= 50 and C.orange or C.grey})
            local rest = {}
            for _, c in ipairs(list) do if c ~= target then rest[#rest + 1] = c end end
            local second = lowest(rest, false)
            if second then
                rows[#rows + 1] = text({{'  then > ', C.dim}, {second.name, C.grey}},
                                       {second.hpp .. '%', second.hpp <= 50 and C.orange or C.dim})
            end
        else
            rows[#rows + 1] = text({{'  next > ', C.dim}, {'no one in range', C.grey}})
        end
    end
end

-- The bottom line: what Spirit Link and Steady Wing gave the wyvern.
function R.bottom(rows, ctx, C, tag)
    local S, set, now = ctx.S, ctx.settings, ctx.now
    local pet = S.pet
    if not pet or pet.kind ~= 'wyvern' or set.drg.buffs == false then return end
    local parts = {}
    local function add(s, c) parts[#parts + 1] = {s, c} end
    local from_link = {}
    for _, e in pairs(S.effects) do
        if e.src == 'link' and (not e.ends or e.ends > now) then from_link[#from_link + 1] = e end
    end
    local items = {}   -- (Job-HUD 4.6: what Spirit Link gave the wyvern isn't shown any more)
    -- Steady Wing: its HP plus what's left of the shield (1.3 x max HP - its HP when used), from
    -- Job-HUD's wyvern tracking (ctx.steady), coloured by the time left on it.
    local st = ctx.steady and ctx.steady()
    if st then
        add('Steady Wing ', C.dim)
        if st.total then
            add('~' .. ctx.commas(st.total), st.left <= 30 and C.orange or C.green)
            add(st.spent and ' (used)' or ' total', C.dim)
        else
            add(clock(st.left), st.left <= 30 and C.orange or C.green)   -- max HP not known yet
        end
    else
        local wing
        for _, e in pairs(S.effects) do if e.src == 'wing' then wing = e end end
        if wing or (R.wing and R.wing.ends > now) then
            add((#items > 0 and '   ' or '') .. 'Wing ', C.dim)
            add('Stoneskin', C.green)
        end
    end
    if #parts > 0 then rows[#rows + 1] = {t = 'line', parts = parts} end
end

return R
