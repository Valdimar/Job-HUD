-- pet_jobs.lua: the per-job part of the HUD: recast cells (with Ready's charges), the
-- automaton's maneuvers, burden and oil, and the luopan's time left.

local D = require('pet_data')
local res = require('resources')

local J = {prev = {}, learned = nil}

local by_name
local function ability(name)
    if not by_name then
        by_name = {}
        for id, a in pairs(res.job_abilities) do
            local n = a.en or a.name
            if n and not by_name[n:lower()] then by_name[n:lower()] = a end
        end
    end
    return by_name[name:lower()]
end
J.ability = ability

-- "Label=Ability,Other" -> {{label, name, entry}, ...}; unknown names are kept so they show '?'.
function J.parse(list)
    local out = {}
    for item in (list or ''):gmatch('[^,]+') do
        item = item:gsub('^%s+', ''):gsub('%s+$', '')
        local label, name = item:match('^([^=]+)=(.+)$')
        if not label then label, name = item, item end
        out[#out + 1] = {label = label, name = name, entry = ability(name)}
    end
    return out
end

function J.list_for(settings, job)
    local custom = settings.recasts and settings.recasts[job]
    if custom and custom ~= '' then return custom end
    return D.DEFAULT_RECASTS[job] or ''
end

local function clock(s)
    s = math.max(0, math.ceil(s))
    if s >= 3600 then return string.format('%d:%02d:%02d', s / 3600, (s % 3600) / 60, s % 60) end
    return string.format('%d:%02d', s / 60, s % 60)
end
J.clock = clock

local function known_set()
    local ok, a = pcall(windower.ffxi.get_abilities)
    local set, any = {}, false
    if ok and type(a) == 'table' then
        for _, id in pairs(a.job_abilities or {}) do set[id] = true any = true end
    end
    return set, any
end

-- Ready / Sic: each charge takes `per` seconds (30 before gear and merits). The time is learned:
-- using one charge adds exactly one charge's time to the recast.
local function charges(rid, remain, per, max)
    local prev = J.prev[rid]
    J.prev[rid] = remain
    if prev and remain > prev + 4 then
        local d = math.floor(remain - prev + 0.5)
        if d >= 5 and d <= 60 and d ~= per then
            J.learned = {rid = rid, seconds = d}
            per = d
        end
    end
    if remain <= 0 then return max, 0, per end
    local have = math.max(0, math.min(max, math.floor((max * per - remain) / per)))
    local next_in = remain - per * (max - have - 1)
    return have, next_in, per
end

-- The cells for this job: {label, value, state = ready|soon|wait|unknown, have, max}
function J.cells(settings, job)
    local list = J.parse(J.list_for(settings, job))
    if #list == 0 then return {} end
    local recasts = windower.ffxi.get_ability_recasts() or {}
    local known, any = known_set()
    local out = {}
    for _, c in ipairs(list) do
        local e = c.entry
        if not e then
            out[#out + 1] = {label = c.label, value = '?', state = 'unknown'}
        elseif not (any and e.type == 'JobAbility' and not known[e.id]) then
            local rid = D.RECAST_ALIAS[e.recast_id] or e.recast_id
            local remain = (rid and (recasts[rid] or recasts[e.recast_id])) or 0
            local cell = {label = c.label, name = e.en or e.name}
            local max = D.CHARGES[rid]
            if max then
                local per = tonumber(settings.charge_seconds) or 30
                local have, next_in
                have, next_in, per = charges(rid, remain, per, max)
                cell.have, cell.max = have, max
                cell.value = have >= max and 'Ready' or clock(next_in)
                cell.state = have > 0 and 'ready' or (next_in <= 5 and 'soon' or 'wait')
            elseif remain <= 0 then
                cell.value, cell.state = 'Ready', 'ready'
            else
                cell.value = clock(remain)
                cell.state = remain <= 10 and 'soon' or 'wait'
            end
            out[#out + 1] = cell
        end
    end
    return out
end

-- Automaton oil in the inventory, re-counted every 5 seconds.
local oil_t, oil_n = -100, 0
function J.oil(now)
    if now - oil_t < 5 then return oil_n end
    oil_t = now
    local n = 0
    local items = windower.ffxi.get_items(0)
    for _, it in ipairs(items or {}) do
        if type(it) == 'table' and D.OIL[it.id] then n = n + (it.count or 1) end
    end
    oil_n = n
    return n
end

-- Active maneuvers per element, from your buffs.
function J.maneuvers(p)
    local m, overload = {}, false
    for _, b in ipairs(p and p.buffs or {}) do
        local e = D.MANEUVER_BUFF[b]
        if e then m[e] = (m[e] or 0) + 1 end
        if b == D.OVERLOAD then overload = true end
    end
    return m, overload
end

-- Head / frame, short: "Valoredge / Sharpshot".
function J.parts(pup)
    local h = D.HEADS[pup.head or 0]
    local f = D.FRAMES[pup.frame or 0]
    if not h and not f then return nil end
    return (h or '?') .. ' / ' .. (f or '?')
end

return J
