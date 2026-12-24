-- pet_view.lua: turns what pet_state knows into rows, then draws the rows with nui (one of the
-- game's own windows) or, without nui, as a plain text box.

local D = require('pet_data')
local J = require('pet_jobs')
local R = require('pet_drg')
local Layer = require('nui_layer')
local res = require('resources')

local V = {w = 300, h = 100, metrics = nil}

local C = {
    white = 'FFFFFFFF', grey = 'B4BCC8FF', dim = '7F8794FF', green = '7CD97CFF', yellow = 'F0E060FF',
    orange = 'FFA040FF', red = 'FF5A5AFF', blue = '78A8FFFF', gold = 'E8C860FF', cyan = '80D8E8FF',
    tp = '8FB8D8FF', bad_bg = '8C202080', good_bg = '20703C80', cell_bg = '00000050',
    rule = 'FFFFFF28', hover = 'FFFFFF30',
}
V.C = C


local function hp_colour(p)
    if not p then return C.grey end
    if p > 75 then return C.green elseif p > 50 then return C.yellow elseif p > 25 then return C.orange end
    return C.red
end

local function tp_colour(tp)
    if tp >= 3000 then return C.orange elseif tp >= 1000 then return C.gold end
    return C.tp
end

local function commas(n)
    n = tonumber(n) or 0
    local s = tostring(math.floor(n))
    local k
    repeat s, k = s:gsub('^(%d+)(%d%d%d)', '%1,%2') until k == 0
    return s
end

-- Text width in the game's body font (its own advance table), or a guess without nui.
V.commas = commas

function V.width(s)
    local m = V.metrics and V.metrics.moji
    if not m then return #s * 7 end
    local w = 0
    for i = 1, #s do w = w + (m[s:byte(i) - 31] or 7) end
    return w
end

local function fit(s, maxw)
    if V.width(s) <= maxw then return s end
    while #s > 1 and V.width(s .. '..') > maxw do s = s:sub(1, -2) end
    return s .. '..'
end

local function tag(id)
    if D.TAGS[id] then return D.TAGS[id] end
    local n = (res.buffs[id] and (res.buffs[id].en or res.buffs[id].name)) or ('#' .. id)
    n = n:gsub(' Down$', '-'):gsub(' Boost$', '+')
    if #n > 9 then n = n:sub(1, 8) end
    return n:sub(1, 1):upper() .. n:sub(2)
end
V.tag = tag

-- Rows --------------------------------------------------------------------------------------

local function gauge(label, frac, colour, right, right_colour)
    return {t = 'gauge', label = label, frac = math.max(0, math.min(1, frac or 0)), colour = colour,
            right = right, right_colour = right_colour}
end

local function text(left, right)
    return {t = 'text', left = left, right = right}
end

local function pet_rows(rows, ctx)
    local S, set, now = ctx.S, ctx.settings, ctx.now
    local pet = S.pet

    -- what it is, and how far away
    local left = {{D.KIND_LABEL[pet.kind] or 'Pet', C.dim}}
    if pet.kind == 'automaton' then
        local parts = J.parts(S.pup)
        if parts then left[#left + 1] = {'  ' .. parts, C.grey} end
    elseif pet.kind == 'luopan' and S.geo_spell then
        left[#left + 1] = {'  ' .. S.geo_spell, C.cyan}
    elseif pet.kind == 'wyvern' then
        -- "The status parameters of <wyvern> have increased." (Job-HUD 4.9): up to 5; after Spirit Link it is 5 at once (5.3)
        -- and better stats; gone on zoning or a new wyvern.
        local n = S.params and S.params.id == pet.id and S.params.n or 0
        if n > 0 then left[#left + 1] = {'  Stats +' .. n .. (n >= 5 and ' (max)' or '/5'), n >= 5 and C.gold or C.green} end
    end
    local dist
    if pet.dist then
        local far = set.far or 20
        dist = {string.format('%.1fy', pet.dist), pet.dist > far and C.red or (pet.dist > far * 0.75 and C.orange or C.grey)}
    end
    rows[#rows + 1] = text(left, dist)

    -- HP / MP / TP
    local hpp = pet.hpp or 0
    local hp_right = (pet.hp_max and pet.hp_max > 0) and (pet.hp .. '/' .. pet.hp_max) or (hpp .. '%')
    -- Wyvern (Job-HUD 5.0): no effect tags; its HP bar flashes red while something an enemy did
    -- is on it, which leaves room for the second Restoring Breath line.
    local hcol = hp_colour(hpp)
    if pet.kind == 'wyvern' then
        local debuffed = false
        for _, e in ipairs(S.effect_list(set.effect_ttl)) do if e.enemy and not e.src then debuffed = true end end
        if debuffed and math.floor(now * 3) % 2 == 0 then hcol = (hcol == C.red) and C.white or C.red end
    end
    rows[#rows + 1] = gauge('HP', hpp / 100, hcol, hp_right, hcol)
    local has_mp = (pet.mp_max and pet.mp_max > 0) or (pet.mpp and pet.mpp > 0) or pet.kind == 'avatar'
    if has_mp then
        local mpp = pet.mpp or 0
        local mp_right = (pet.mp_max and pet.mp_max > 0) and (pet.mp .. '/' .. pet.mp_max) or (mpp .. '%')
        rows[#rows + 1] = gauge('MP', mpp / 100, C.blue, mp_right, C.grey)
    end
    if pet.kind ~= 'luopan' then
        local tp = pet.tp or 0
        local right = tostring(tp)
        local rate = set.show.tprate and S.tp_rate()
        if rate and rate > 0 then right = right .. string.format('  +%d/s', math.floor(rate + 0.5)) end
        rows[#rows + 1] = gauge('TP', tp / 3000, tp_colour(tp), right, tp >= 1000 and C.gold or C.grey)
        if rate and rate > 0 and tp < 1000 and set.show.tprate then
            rows[#rows].note = string.format('1000 in %ds', math.ceil((1000 - tp) / rate))
        end
    else
        local left_s = S.luopan_left()
        if left_s then
            rows[#rows + 1] = text({{'Luopan lasts about ', C.dim}, {J.clock(left_s), left_s < 30 and C.orange or C.white}})
        end
    end

    -- target
    if set.show.target and pet.kind ~= 'wyvern' then   -- the wyvern always fights your target
        local tname = pet.target_id and S.mob_name(pet.target_id)
        if tname then
            local tm = windower.ffxi.get_mob_by_id(pet.target_id)
            local r = tm and tm.hpp and {tm.hpp .. '%', hp_colour(tm.hpp)} or nil
            rows[#rows + 1] = text({{pet.engaged and 'Fighting ' or 'Target ', C.dim}, {tname, C.white}}, r)
        elseif set.show.idle_line then
            rows[#rows + 1] = text({{pet.engaged and 'Fighting' or 'Idle', C.dim}})
        end
    end

    -- what it's doing / did
    if set.show.action then
        local c = S.casting
        if c and now - c.t < 15 then
            rows[#rows + 1] = text({{c.verb .. ' ', C.yellow}, {c.name, C.white},
                                    {c.target ~= '' and ('  > ' .. c.target) or '', C.grey}},
                                   {string.format('%.1fs', now - c.t), C.dim})
        elseif S.last and now - S.last.t < (set.action_seconds or 30) and not (pet.kind == 'wyvern' and S.last == S.breath) then
            local l = S.last
            local r
            if l.how == 'damage' then r = {commas(l.amount), C.white}
            elseif l.how == 'heal' then r = {'+' .. commas(l.amount), C.green}
            elseif l.how == 'miss' then r = {'miss', C.dim}
            elseif l.how == 'interrupted' then r = {'interrupted', C.orange} end
            rows[#rows + 1] = text({{l.name, C.grey}, {l.target ~= '' and ('  > ' .. l.target) or '', C.dim}}, r)
        end
    end

    -- status effects on the pet (not for the wyvern: its HP bar flashes instead)
    if set.show.effects and pet.kind ~= 'wyvern' then
        local chips = {}
        for _, e in ipairs(S.effect_list(set.effect_ttl)) do
          if not e.src then
            local s = tag(e.id)
            if e.ends then s = s .. ' ' .. J.clock(e.ends - now) end
            chips[#chips + 1] = {s = s, enemy = e.enemy, id = e.id}
          end
        end
        if #chips > 0 then rows[#rows + 1] = {t = 'chips', chips = chips} end
    end
end

local function job_rows(rows, ctx)
    local S, set, p, now = ctx.S, ctx.settings, ctx.player, ctx.now
    local job = p.main_job
    if job == 'PUP' and set.show.job then
        local m, overload = J.maneuvers(p)
        local chips = {}
        for _, e in ipairs(D.ELEMENTS) do
            local n = m[e] or 0
            local heat = math.floor((S.burden[e] or 0) + 0.5)
            if n > 0 or heat > 15 then
                local risk = heat - S.threshold
                chips[#chips + 1] = {s = D.ELEMENT_LABEL[e] .. ' ' .. n .. (set.show.burden and ('  ' .. heat) or ''),
                                     colour = risk > 33 and C.red or (risk > 0 and C.orange or C.white),
                                     risk = risk}
            end
        end
        local oil = J.oil(now)
        local left = {{'Oil ', C.dim}, {tostring(oil), oil == 0 and C.red or (oil < 5 and C.orange or C.white)}}
        if overload then left[#left + 1] = {'   OVERLOAD', C.red} end
        local worst
        for _, c in ipairs(chips) do if c.risk > 0 and (not worst or c.risk > worst) then worst = c.risk end end
        rows[#rows + 1] = text(left, worst and {'risk ' .. worst .. '%', worst > 33 and C.red or C.orange} or nil)
        if #chips > 0 then rows[#rows + 1] = {t = 'chips', chips = chips, plain = true} end
    end
    if job == 'DRG' and set.show.job then R.rows(rows, ctx, C, tag, text) end
    if set.show.recasts then
        local cells = J.cells(set, job)
        if J.learned then
            if ctx.on_learned then ctx.on_learned(J.learned) end
            J.learned = nil
        end
        if #cells > 0 then
            rows[#rows + 1] = {t = 'rule'}
            rows[#rows + 1] = {t = 'cells', cells = cells}
        end
    end
    if job == 'DRG' and set.show.job then R.bottom(rows, ctx, C, tag) end
end

-- The rows for the whole window, and its title.
function V.model(ctx)
    local rows = {}
    local title
    if ctx.S.pet then
        title = ctx.S.pet.name ~= '' and ctx.S.pet.name or 'Pet'
        pet_rows(rows, ctx)
    else
        title = 'PetHUD'
        rows[#rows + 1] = text({{'No pet out', C.dim}})
    end
    job_rows(rows, ctx)
    return {title = title, rows = rows}
end

-- Drawing with nui --------------------------------------------------------------------------

local function cell_cols(n) return n >= 4 and 4 or n end

-- The layout in Lua units, from the top-left of the window. Returns height.
local function place(model, set, b)
    local W = set.width
    local P = set.padding
    local LINE = set.line
    local top = P.top
    local x0, x1 = P.x, W - P.x
    local y = top

    local function txt(x, yy, s, c) if b then b:text(x, yy, s, c) end end

    for _, r in ipairs(model.rows) do
        if r.t == 'text' then
            local rw = 0
            if r.right then
                rw = V.width(r.right[1])
                txt(x1 - rw, y, r.right[1], r.right[2])
            end
            local x = x0
            local room = x1 - x0 - (rw > 0 and rw + 10 or 0)
            for _, part in ipairs(r.left or {}) do
                if part[1] ~= '' then
                    local s = fit(part[1], room - (x - x0))
                    txt(x, y, s, part[2])
                    x = x + V.width(s)
                end
            end
            y = y + LINE
        elseif r.t == 'gauge' then
            local lw = 26
            local rw = set.gauge_right
            local gx, gw = x0 + lw, (x1 - x0) - lw - rw - 8
            txt(x0, y, r.label, C.grey)
            if b then b:gauge(gx, y + math.floor((LINE - set.gauge_h) / 2), gw, set.gauge_h, r.frac, r.colour) end
            local s = fit(r.right, rw)
            txt(x1 - V.width(s), y, s, r.right_colour or C.white)
            y = y + LINE
            if r.note then
                local n = r.note
                txt(x1 - V.width(n), y - 2, n, C.dim)
                y = y + LINE - 4
            end
        elseif r.t == 'chips' then
            local x = x0
            local ch = LINE - 1
            for _, c in ipairs(r.chips) do
                local w = V.width(c.s) + 8
                if x > x0 and x + w > x1 then
                    x = x0
                    y = y + ch + 2
                end
                if b then
                    if not r.plain then b:rect(x, y, x + w, y + ch, c.enemy and C.bad_bg or C.good_bg)
                    else b:rect(x, y, x + w, y + ch, C.cell_bg) end
                    b:text(x + 4, y, c.s, c.colour or C.white)
                end
                x = x + w + 4
            end
            y = y + ch + 3
        elseif r.t == 'line' then
            -- coloured parts, wrapped at part boundaries
            local x = x0
            for _, part in ipairs(r.parts) do
                local s = part[1]
                local w = V.width(s)
                if x > x0 and x + w > x1 then
                    x = x0
                    y = y + LINE
                    s = s:gsub('^%s+', '')
                    w = V.width(s)
                end
                s = fit(s, x1 - x)
                txt(x, y, s, part[2])
                x = x + V.width(s)
            end
            y = y + LINE
        elseif r.t == 'rule' then
            if b then b:rect(x0, y + 2, x1, y + 3, C.rule) end
            y = y + 6
        elseif r.t == 'cells' then
            local n = #r.cells
            local cols = cell_cols(n)
            local gap = 4
            local cw = math.floor(((x1 - x0) - gap * (cols - 1)) / cols)
            local chh = LINE * 2
            for i, c in ipairs(r.cells) do
                local col = (i - 1) % cols
                local row = math.floor((i - 1) / cols)
                local cx = x0 + col * (cw + gap)
                local cy = y + row * (chh + gap)
                if b then
                    b:rect(cx, cy, cx + cw, cy + chh, C.cell_bg)
                    b:text(cx + 4, cy, fit(c.label, cw - 8 - (c.max and (c.max * 6) or 0)), C.dim)
                    if c.max then
                        for k = 1, c.max do
                            local px = cx + cw - 4 - (c.max - k + 1) * 6
                            b:rect(px, cy + 5, px + 4, cy + 9, k <= c.have and C.green or '50505080')
                        end
                    end
                    local col_v = c.state == 'ready' and C.green or (c.state == 'soon' and C.orange or
                                  (c.state == 'unknown' and C.red or C.white))
                    b:text(cx + 4, cy + LINE - 1, fit(c.value, cw - 8), col_v)
                end
            end
            y = y + math.ceil(n / cols) * (chh + gap) - gap + 2
        end
    end
    return y + P.bottom
end

-- The layer for the window, drawn at 0,0 (PetHUD.lua places it with layer_pos).
function V.layer(model, set)
    local h = place(model, set, nil)
    local b = Layer.new()
    b:window(0, 0, set.width, h, model.title)
    place(model, set, b)
    V.w, V.h = set.width, h
    return b:out(), set.width, h
end

-- Job-HUD: draw the rows into someone else's layer (its pet column), at ox, oy, w wide, nothing
-- below oy + max_h. The pet's name goes first as a heading (there is no frame of its own).
function V.draw_into(b, model, set, ox, oy, w, max_h)
    local set2 = setmetatable({width = w, padding = {x = 0, top = 0, bottom = 0}}, {__index = set})
    local bottom = oy + max_h
    local lh = set.line or 16
    local wrap = {
        text = function(_, x, y, str, c) if oy + y + lh <= bottom + 1 then b:text(ox + x, oy + y, str, c) end end,
        rect = function(_, x0, y0, x1, y1, c) if oy + y1 <= bottom + 1 then b:rect(ox + x0, oy + y0, ox + x1, oy + y1, c) end end,
        gauge = function(_, x, y, gw, gh, frac, c) if oy + y + gh <= bottom + 1 then b:gauge(ox + x, oy + y, gw, gh, frac, c) end end,
    }
    local rows = { text({{model.title, C.gold}}) }
    for _, r in ipairs(model.rows) do rows[#rows + 1] = r end
    return place({title = model.title, rows = rows}, set2, wrap)
end

-- The same rows as text, for the fallback text box (Windower's texts).
local function cs(c)
    local r, g, bl = tonumber(c:sub(1, 2), 16), tonumber(c:sub(3, 4), 16), tonumber(c:sub(5, 6), 16)
    return string.format('\\cs(%d,%d,%d)', r, g, bl)
end

local function bar(frac, n)
    local k = math.floor(frac * n + 0.5)
    return string.rep('|', k) .. string.rep('.', n - k)
end

function V.text(model, set)
    local lines = {cs(C.gold) .. model.title .. '\\cr'}
    for _, r in ipairs(model.rows) do
        if r.t == 'text' then
            local s = ''
            for _, p in ipairs(r.left or {}) do s = s .. cs(p[2]) .. p[1] .. '\\cr' end
            if r.right then s = s .. '  ' .. cs(r.right[2]) .. r.right[1] .. '\\cr' end
            lines[#lines + 1] = s
        elseif r.t == 'gauge' then
            lines[#lines + 1] = string.format('%s %s%s\\cr %s%s\\cr%s', r.label, cs(r.colour), bar(r.frac, 20),
                                              cs(r.right_colour or C.white), r.right, r.note and ('  ' .. r.note) or '')
        elseif r.t == 'chips' then
            local parts = {}
            for _, c in ipairs(r.chips) do
                parts[#parts + 1] = cs(c.colour or (c.enemy and C.red or C.green)) .. '[' .. c.s .. ']\\cr'
            end
            lines[#lines + 1] = table.concat(parts, ' ')
        elseif r.t == 'line' then
            local s = ''
            for _, p in ipairs(r.parts) do s = s .. cs(p[2]) .. p[1] .. '\\cr' end
            lines[#lines + 1] = s
        elseif r.t == 'rule' then
            lines[#lines + 1] = cs(C.dim) .. string.rep('-', 34) .. '\\cr'
        elseif r.t == 'cells' then
            local parts = {}
            for _, c in ipairs(r.cells) do
                local col = c.state == 'ready' and C.green or (c.state == 'soon' and C.orange or C.white)
                local pips = c.max and (' ' .. c.have .. '/' .. c.max) or ''
                parts[#parts + 1] = c.label .. pips .. ' ' .. cs(col) .. c.value .. '\\cr'
                if #parts % 3 == 0 then
                    lines[#lines + 1] = table.concat(parts, '   ')
                    parts = {}
                end
            end
            if #parts > 0 then lines[#lines + 1] = table.concat(parts, '   ') end
        end
    end
    return table.concat(lines, '\n')
end

return V
