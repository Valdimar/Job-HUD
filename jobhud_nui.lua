--[[
    Job-HUD: the panel drawn with nui (github.com/jintawk/nui) as one of the game's own windows.

    The same interface as jobhud_display.lua (the text fallback), so Job-HUD.lua doesn't care which
    one draws: init / destroy / measure / layout / render / show / hide / hit / cell_at / tip_at /
    tip / fade / alarm / size / party_* and the rest. It takes the same model (rows and columns as
    strings with \cs(r,g,b)...\cr colour codes, the cells as tables) and draws it:

      * a window frame in the window style you picked in the game's config (changes with it),
      * the job ("WAR99/SAM49") as the frame's title, the header squares on the first line,
      * the rows and the right-hand column in the game's own font, each word placed on a column
        grid so things that line up in the text version still line up,
      * the cooldown grid as coloured cells with the label and time centred,
      * the party window as a second frame, the hover
        details as a small box by the mouse, the COR bust animation.

    Coordinates: everything Job-HUD.lua passes in or gets back (settings.pos, mouse positions,
    sizes) is in the mouse event's space (UI pixels), exactly as with the text version. Inside,
    drawing is in nui's Lua units: window pixels / f, f = the UI scale unless //jhud ui scale says
    otherwise. With the default scale the two are the same numbers.

    Needs libs/_jobhud.dll (plugin/, see the README). Without it, or when nui can't hook the game,
    display.failed says why and Job-HUD.lua switches to the text version.
]]

local display = {}

local LAYER_MAIN, LAYER_PARTY, LAYER_GIF, LAYER_TIP = 1, 2, 3, 4

-- Layout, in Lua units.
local PAD = 10        -- frame edge to the text, left and right
local TOP = 18        -- frame top to the first line (the frame's own top edge and title)
local BOTTOM = 8      -- last line to the frame's bottom edge
local LH = 16         -- line height of the game's font
local GUT = 12        -- between the rows, the grid and the right-hand column
local GAP = 3         -- between cells
local SQ = 8          -- header square

local S, COL
local nui, L
local state = 'off'   -- off | waiting | live | failed
local state_msg = ''
local next_try = 0
local moji
local metrics
local f_scale, uiscale = 1, 1
local wintype_now, next_wt = nil, 0
local created, shown = false, false
local FADE = 1
local alarm_on = false
local geom = {}       -- last layout, Lua units
local regions = {}    -- hover regions from the last render
local sent = {}       -- layer id -> last text sent
local tip_state = nil
local pw = { model = nil, geom = nil, shown = false }
local anim = { handles = nil, times = nil, total = 0 }

display.failed = nil  -- set when nui can't draw: Job-HUD.lua falls back to the text version

------------------------------------------------------------------------------------------
-- nui
------------------------------------------------------------------------------------------

local function compute_scale()
    local ws = windower.get_windower_settings()
    uiscale = (ws.ui_x_res and ws.ui_x_res > 0) and ws.x_res / ws.ui_x_res or 1
    local sc = S and S.nui and S.nui.scale or 'ui'
    if sc == 'one' then f_scale = 1
    elseif tonumber(sc) then f_scale = uiscale * tonumber(sc)
    else f_scale = uiscale end
    f_scale = math.max(0.25, math.min(4, f_scale))
    return ws
end

local function apply_screen()
    local ws = compute_scale()
    if nui then nui.screen(ws.x_res, ws.y_res, true, f_scale) end
end

-- Mouse space (Windower's mouse event, settings.pos) <-> Lua units.
local function mouse_factor()
    local mf = (S and S.nui and S.nui.mouse == 'window') and 1 or uiscale
    return mf / f_scale
end
local function to_lua(v) return v * mouse_factor() end
local function to_mouse(v) return v / mouse_factor() end

local function try_start()
    local ok, msg, retry = nui.start()
    state_msg = tostring(msg or '')
    if ok then
        state = 'live'
        local m = nui.metrics()
        moji = m and m.moji
        local t = nui.wtread()
        if type(t) == 'number' and t >= 1 and t <= 8 then nui.wintype(t) wintype_now = t end
        sent = {}
    elseif retry then
        state = 'waiting'
        next_try = os.clock() + math.max(retry / 1000, 1)
    else
        state = 'failed'
        display.failed = 'nui can\'t hook the game: ' .. state_msg
    end
end

local function load_nui()
    if nui or state == 'failed' then return end
    package.cpath = windower.addon_path:gsub('\\', '/') .. 'libs/?.dll;' .. package.cpath
    local ok, mod = pcall(require, '_jobhud')
    if not ok or type(mod) ~= 'table' then
        state, state_msg = 'failed', 'libs/_jobhud.dll is missing or won\'t load'
        display.failed = state_msg
        return
    end
    nui = mod
    L = require('nui_layer')
    apply_screen()
    state = 'waiting'
    try_start()
end

-- The game's font: width of a string in Lua units.
local function tw(s)
    local w = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x20 or b > 0x7E then b = 0x3F end
        w = w + (moji and moji[b - 0x1F] or 7)
    end
    return w
end

local function ascii(s) return (tostring(s or ''):gsub('[^\32-\126]', '?')) end

local function hex(c, mult)
    if not c then return 'FFFFFFFF' end
    local a = math.floor((c.alpha or 255) * (mult or 1) + 0.5)
    return ('%02X%02X%02X%02X'):format(c.red or 255, c.green or 255, c.blue or 255, math.max(0, math.min(255, a)))
end

local TEXT_DEFAULT = { red = 235, green = 235, blue = 235 }

-- '\cs(r,g,b)AB\cr  C' -> { {col = 0, text = 'AB', c = {..}}, {col = 4, text = 'C', c = default} }:
-- every word with the column (character) it starts at and its colour.
local function words(line, default)
    local out = {}
    local col = 0
    local cur = default
    local i, n = 1, #line
    local word, wcol, wc = nil, 0, nil
    local function flush()
        if word and word ~= '' then out[#out + 1] = { col = wcol, text = word, c = wc } end
        word = nil
    end
    while i <= n do
        local r, g, b, e = line:match('^\\cs%((%d+),%s*(%d+),%s*(%d+)%)()', i)
        if r then
            flush()
            cur = { red = tonumber(r), green = tonumber(g), blue = tonumber(b) }
            i = e
        elseif line:sub(i, i + 2) == '\\cr' then
            flush()
            cur = default
            i = i + 3
        else
            local ch = line:sub(i, i)
            if ch == ' ' then
                flush()
            else
                if not word then word, wcol, wc = '', col, cur end
                word = word .. ch
            end
            col = col + 1
            i = i + 1
        end
    end
    flush()
    return out
end

local function plain(s) return (tostring(s or ''):gsub('\\cs%b()', ''):gsub('\\cr', '')) end

-- Draw a block of lines (colour-coded) from x, y on a column grid of cw.
local function text_block(b, x, y, text, cw, max_lines, mult)
    local ln = 0
    for line in (tostring(text or '') .. '\n'):gmatch('(.-)\n') do
        if max_lines and ln >= max_lines then break end
        for _, w in ipairs(words(line, TEXT_DEFAULT)) do
            b:text(x + w.col * cw, y + ln * LH, ascii(w.text), hex(w.c, mult))
        end
        ln = ln + 1
    end
end

-- Centred text in a box of width w.
local function centred(b, x, y, w, s, c, mult)
    s = ascii(s or '')
    if s == '' then return end
    b:text(x + math.floor((w - tw(s)) / 2), y, s, hex(c, mult))
end

------------------------------------------------------------------------------------------
-- Layout
------------------------------------------------------------------------------------------

local function grid_on() return S.grid.enabled and S.layout.columns > 0 and S.layout.grid_rows > 0 end
local function left_chars()
    if S.compact_mode then return tonumber(S.layout.right_width) or 22 end
    return S.layout.width
end
local function right_chars()
    if S.compact_mode or S.one_column ~= false then return 0 end
    return tonumber(S.layout.right_width) or 0
end

function display.capacity()
    if not grid_on() then return 0 end
    return S.layout.columns * S.layout.grid_rows
end

local function sizes()
    local cw = metrics.cw
    local Lo, G = S.layout, S.grid
    local z = {}
    z.cell_w = math.floor(G.cell_chars * cw + 8)
    z.cell_h = 2 * LH + 4
    if grid_on() then
        z.cols, z.grows = Lo.columns, Lo.grid_rows
        z.grid_w = z.cols * z.cell_w + (z.cols - 1) * GAP
        z.grid_h = z.grows * z.cell_h + (z.grows - 1) * GAP
    else
        z.cols, z.grows, z.grid_w, z.grid_h = 0, 0, 0, 0
    end
    local lines = tonumber(Lo.lines) or 0
    if lines <= 0 then lines = grid_on() and math.max(1, math.floor(z.grid_h / LH)) or 10 end
    z.lines = lines
    z.rows_w = left_chars() * cw
    z.rows_h = lines * LH
    z.under_h = 0
    z.right_w = right_chars() * cw
    -- The pet column (jobhud_pet.lua), right of the grid: on pet jobs or while a pet is out.
    z.pet_w = 0
    if not S.compact_mode and right_chars() == 0 and display.pet and display.pet.active() then
        z.pet_w = tonumber(S.pet and S.pet.width) or 250
    end
    return z
end

function display.layout()
    if not metrics then return nil end
    local z = sizes()
    local inner_w = z.rows_w + (z.grid_w > 0 and GUT or 0) + z.grid_w + (z.right_w > 0 and GUT + z.right_w or 0)
    return { lines = z.lines, width = left_chars(), right = right_chars(),
             header = math.floor(inner_w / metrics.cw) }
end

function display.span_chars(n)
    if not metrics then return n * S.grid.cell_chars end
    local z = sizes()
    return math.floor((n * z.cell_w + (n - 1) * GAP - 6) / metrics.cw)
end

------------------------------------------------------------------------------------------
-- Life cycle
------------------------------------------------------------------------------------------

local function layer(id, text)
    if state ~= 'live' then return end
    if text == nil or text == '' then
        if sent[id] then nui.layer(id) sent[id] = nil end
        return
    end
    if sent[id] == text then return end
    local ok, err = nui.layer(id, id, text)
    if not ok and err then
        if not display.layer_error then display.layer_error = tostring(err) end
    end
    sent[id] = text
end

local function clear_layers()
    for _, id in ipairs({ LAYER_MAIN, LAYER_PARTY, LAYER_GIF, LAYER_TIP }) do layer(id, nil) end
end

function display.init(settings, colors)
    S = settings
    COL = colors or settings.colors
    S.nui = S.nui or {}
    load_nui()
    if nui then apply_screen() end
    clear_layers()
    created, shown, geom, regions, FADE, tip_state = true, false, {}, {}, 1, nil
    pw = { model = nil, geom = nil, shown = false }
end

function display.destroy()
    if not created then return end
    clear_layers()
    created, shown, geom, regions = false, false, {}, {}
end

-- On unload: leave nui (before saving anything, as nui asks).
function display.stop()
    clear_layers()
    if anim.handles and nui then for _, h in ipairs(anim.handles) do pcall(nui.tex_free, h) end end
    anim.handles = nil
    if nui and (state == 'live' or state == 'waiting') then pcall(nui.stop) end
    state = 'off'
end

-- True once nui is drawing and the font is known. Called every tick until it is.
function display.measure()
    if state == 'waiting' and os.clock() >= next_try then try_start() end
    if state ~= 'live' then return false end
    if not metrics then
        -- One column of the grid: wide enough for the widest digit, so numbers line up.
        local cw = 0
        for d = 0, 9 do cw = math.max(cw, tw(tostring(d))) end
        local caps = tw('ABCDEFGHIJKLMNOPQRSTUVWXYZ') / 26
        metrics = { cw = math.max(6, math.floor(math.max(cw, caps) + 0.5)), lh = LH }
    end
    return true
end

function display.metrics() return metrics end
function display.nui_module() return state == 'live' and nui or nil end
function display.scale() return f_scale end

function display.status_line()
    local s = 'nui: ' .. state .. (state_msg ~= '' and (' (' .. state_msg .. ')') or '')
    if nui and state == 'live' then
        local ok, st = pcall(nui.status)
        if ok and type(st) == 'table' and st.describe then s = s .. '; ' .. tostring(st.describe) end
    end
    return s
end

------------------------------------------------------------------------------------------
-- Visibility
------------------------------------------------------------------------------------------

function display.show()
    if not created or not metrics or shown then return end
    shown = true
end

function display.hide()
    if not created then return end
    if shown then shown = false end
    clear_layers()
    tip_state = nil
    pw.shown = false
end

function display.visible() return shown end
function display.hide_tip() tip_state = nil layer(LAYER_TIP, nil) end

------------------------------------------------------------------------------------------
-- Paint
------------------------------------------------------------------------------------------

local function cs(c, s)
    return ('\\cs(%d,%d,%d)%s\\cr'):format(c.red, c.green, c.blue, s)
end
display.cs = cs

local function center(s, w)
    local n = #s
    if n >= w then return s:sub(1, w) end
    local left = math.floor((w - n) / 2)
    return (' '):rep(left) .. s .. (' '):rep(w - n - left)
end
display.center = center

-- A cell's colour drawn over the window: a little see-through, so the game's additive text on it
-- stays readable.
local function cell_rect(b, x, y, w, h, c, mult)
    if not c then return end
    b:rect(x, y, x + w, y + h, hex(c, 0.75 * (mult or 1)))
end

local function draw_cells(b, model, z, gx, gy)
    local G = S.grid
    local F = FADE
    local cw = metrics.cw
    local covered = {}
    -- Background: the empty well.
    b:rect(gx - 2, gy - 2, gx + z.grid_w + 2, gy + z.grid_h + 2, hex(COL.recess, 0.6 * F))
    for i = 1, z.cols * z.grows do
        local c = model.cells[i]
        local r, cc = math.floor((i - 1) / z.cols), (i - 1) % z.cols
        local cx = gx + cc * (z.cell_w + GAP)
        local cy = gy + r * (z.cell_h + GAP)
        local sw, sh = 1, 1
        if c and c.box then sw, sh = 2, 2 end
        if c and c.span then sw, sh = c.span[1] or 1, c.span[2] or 1 end
        local w = sw * z.cell_w + (sw - 1) * GAP
        local h = sh * z.cell_h + (sh - 1) * GAP
        geom.cells[i] = { x = cx, y = cy, w = z.cell_w, h = z.cell_h }
        if c and c.box then
            cell_rect(b, cx, cy, w, h, c.color or COL.empty, F)
            for k = 1, math.max(4, #c.box) do
                local s = c.box[k]
                if s and s ~= '' then b:text(cx + 5, cy + 3 + (k - 1) * LH, ascii(s), hex(c.text_color or COL.text, F)) end
            end
        elseif c and c.meter then
            -- Stratagem bubbles: one bar across the row, a segment each, filling as they charge.
            local n = #c.meter
            local total = z.cols * z.cell_w + (z.cols - 1) * GAP
            local segw = (total - (n - 1) * GAP) / n
            local bx = gx
            for k = 1, n do
                local sg = c.meter[k]
                local sx = bx + (k - 1) * (segw + GAP)
                local base = COL.empty
                b:rect(sx, cy, sx + segw, cy + z.cell_h, hex(base, (sg.locked and 0.4 or 1) * F))
                if (sg.fill or 0) > 0 then
                    b:rect(sx, cy, sx + segw * math.min(1, sg.fill), cy + z.cell_h, hex(sg.color or COL.ready, 0.75 * F))
                end
                local tc = (sg.fill or 0) > 0 and c.text_color or c.dim_color
                centred(b, sx, cy + 2, segw, sg.text or '', tc or COL.text, F)
                centred(b, sx, cy + 2 + LH, segw, sg.value or '', c.text_color or COL.text, F)
            end
        elseif c and c.covered then
            -- part of a wider cell drawn by its owner
        elseif c and not c.empty then
            local col = c.color
            if c.flash and math.floor(os.clock() * 4) % 2 == 0 then
                local f = c.flash_color or COL.ind_high
                col = { alpha = c.flash_color and (f.alpha or 235) or 235, red = f.red, green = f.green, blue = f.blue }
            end
            cell_rect(b, cx, cy, w, h, col, F)
            centred(b, cx, cy + 2, w, c.label, c.label_color or COL.text, F)
            centred(b, cx, cy + 2 + LH, w, c.value, c.value_color or COL.text, F)
        else
            cell_rect(b, cx, cy, z.cell_w, z.cell_h, COL.empty, F)
        end
    end
    return covered
end

-- Header squares on the first line, from the right edge leftwards; ones that would run into
-- the job text are dropped (keep = dropped last).
local function draw_indicators(b, model, x, y, right_edge, left_limit)
    local list = {}
    for i, ind in ipairs(model.indicators or {}) do list[i] = ind end
    local function width(ind) return SQ + 4 + tw(plain(ind.label)) end
    local function total()
        local t = 0
        for i, ind in ipairs(list) do t = t + width(ind) + (i > 1 and 12 or 0) end
        return t
    end
    while #list > 0 and right_edge - total() < left_limit do
        local drop = #list
        for i = #list, 1, -1 do if not list[i].keep then drop = i break end end
        table.remove(list, drop)
    end
    model.indicators = list
    local cx = right_edge - total()
    regions.inds = {}
    for i, ind in ipairs(list) do
        local w = width(ind)
        local sy = y + math.floor((LH - SQ) / 2)
        b:rect(cx, sy, cx + SQ, sy + SQ, hex(ind.color))
        for _, wd in ipairs(words(ind.label, TEXT_DEFAULT)) do
            b:text(cx + SQ + 4, y, ascii(wd.text), hex(wd.c))
        end
        regions.inds[i] = { x = cx, y = y, w = w, h = LH, tip = ind.tip }
        cx = cx + w + 12
    end
end

-- COR bust animation: the frames are loaded as pictures the first time it plays.
local function anim_layer(g, rx, ry, right_w)
    if not (g and nui) then return nil end
    if not anim.handles then
        anim.handles = {}
        local dir = windower.addon_path .. 'images/showbiz/'
        local ok, times = pcall(dofile, dir .. 'frames.lua')
        if ok and type(times) == 'table' then
            anim.times, anim.total = times, 0
            for i, t in ipairs(times) do
                anim.total = anim.total + t
                local okh, h, w0, h0 = pcall(nui.tex_load, dir .. ('%02d.png'):format(i), 256, 256)
                anim.handles[i] = okh and h or false
                anim.size = anim.size or (okh and w0 and { w0, h0 })
            end
        end
    end
    if #anim.handles == 0 then return nil end
    local h = g.lines * LH - 2
    local w = h * 4 / 3
    if w > right_w then w = right_w h = w * 3 / 4 end
    local y = ry + (g.line - 1) * LH - h - 1
    local t = (os.clock() * 1000) % anim.total
    local k = 1
    for i, d in ipairs(anim.times) do
        if t < d then k = i break end
        t = t - d
    end
    local hd = anim.handles[k]
    if not hd then return nil end
    local tsz = anim.size or { 256, 192 }
    local text_w = math.min(right_w, 21 * metrics.cw)
    local b = L.new()
    b:pic(hd, rx + math.max(0, (text_w - w) / 2), y, w, h, 0, 0, tsz[1], tsz[2], 'FFFFFFFF', 'linear')
    return b:out()
end

function display.render(model)
    if not created or not metrics or state ~= 'live' then return end
    -- The window style can change in the game's config: follow it.
    if os.clock() >= next_wt then
        next_wt = os.clock() + 2
        local t = nui.wtread()
        if type(t) == 'number' and t >= 1 and t <= 8 and t ~= wintype_now then nui.wintype(t) wintype_now = t sent = {} end
        apply_screen()
    end
    local cw = metrics.cw
    local z = sizes()
    local x, y = math.floor(to_lua(S.pos.x)), math.floor(to_lua(S.pos.y))
    local grid = z.grid_w > 0
    local right = z.right_w > 0
    local header_y = y + TOP
    local body_y = header_y + LH + 4
    local inner_w = z.rows_w + (grid and GUT or 0) + z.grid_w + (right and GUT + z.right_w or 0)
        + (z.pet_w > 0 and GUT + z.pet_w or 0)
    local inner_h = math.max(z.rows_h, z.grid_h + z.under_h)
    local W = math.floor(inner_w + 2 * PAD)
    local H = math.floor(body_y - y + inner_h + BOTTOM)
    local lx = x + PAD
    local gx = lx + z.rows_w + (grid and GUT or 0)
    local gy = body_y
    local rx = gx + z.grid_w + GUT
    geom = { x = x, y = y, w = W, h = H, cells = {},
             left = { x = lx, y = body_y }, right = right and { x = rx, y = body_y } or nil }
    regions = { model = model, inds = {} }

    local b = L.new()
    b:window(x, y, W, H, ascii(plain(model.header)))
    -- Low-HP alarm: a red edge round the window, blinking.
    if alarm_on and math.floor(os.clock() * 4) % 2 == 0 then
        local c = hex(COL.ind_bad, 0.9)
        b:rect(x - 2, y - 2, x + W + 2, y, c)
        b:rect(x - 2, y + H, x + W + 2, y + H + 2, c)
        b:rect(x - 2, y, x, y + H, c)
        b:rect(x + W, y, x + W + 2, y + H, c)
    end
    draw_indicators(b, model, lx, header_y, x + W - PAD, lx)
    text_block(b, lx, body_y, model.rows, cw, z.lines)
    if grid then
        draw_cells(b, model, z, gx, gy)
    end
    if right and model.right then text_block(b, rx, body_y, model.right, cw, z.lines) end
    if z.pet_w > 0 then
        local px = gx + z.grid_w + GUT
        -- a thin rule between the grid and the pet
        b:rect(px - GUT / 2, body_y, px - GUT / 2 + 1, body_y + inner_h, '' .. hex(COL.recess, 0.8))
        display.pet.draw(b, px, body_y - 2, z.pet_w, inner_h + 2, { moji = moji })
    end
    layer(LAYER_MAIN, b:out())
    -- (the bust animation plays in whichever column has the showbiz line)
    if right then layer(LAYER_GIF, anim_layer(model.gif, rx, body_y, z.right_w))
    else layer(LAYER_GIF, anim_layer(model.gif, lx, body_y, z.rows_w)) end
end

function display.alarm(on) alarm_on = on and true or false end

function display.invalidate()
    sent = {}
    geom = {}
end

function display.fade(f)
    FADE = math.max(0, math.min(1, f))
end
function display.faded() return FADE end

------------------------------------------------------------------------------------------
-- Mouse
------------------------------------------------------------------------------------------

local function inside(r, mx, my) return r and mx >= r.x and mx < r.x + r.w and my >= r.y and my < r.y + r.h end

function display.hit(mx, my)
    if not (shown and geom.w) then return false end
    mx, my = to_lua(mx), to_lua(my)
    return mx >= geom.x and mx <= geom.x + geom.w and my >= geom.y - 12 and my <= geom.y + geom.h
end

function display.cell_at(mx, my)
    if not (shown and geom.cells) then return nil end
    mx, my = to_lua(mx), to_lua(my)
    for i, r in pairs(geom.cells) do
        if inside(r, mx, my) then return i end
    end
end

function display.tip_at(mx, my)
    if not (shown and metrics and regions.model) then return nil end
    mx, my = to_lua(mx), to_lua(my)
    for _, r in ipairs(regions.inds or {}) do
        if inside(r, mx, my) then return r.tip end
    end
    local cells = regions.model.cells or {}
    for i, r in pairs(geom.cells or {}) do
        if inside(r, mx, my) then
            local c = cells[i]
            return c and not c.empty and c.tip or nil
        end
    end
    local cw = metrics.cw
    for side, list in pairs(regions.model.hovers or {}) do
        local o = geom[side]
        if o and my >= o.y and mx >= o.x then
            local ln = math.floor((my - o.y) / LH)
            local col = (mx - o.x) / cw
            for _, h in ipairs(list) do
                if h.line == ln and col >= h.c0 and col < h.c1 then return h.tip end
            end
        end
    end
end

-- Hover details: a small box by the mouse, kept on screen.
function display.tip(text, mx, my)
    if not text or not created or state ~= 'live' then
        if tip_state then tip_state = nil layer(LAYER_TIP, nil) end
        return
    end
    local lines = {}
    for ln in (tostring(text) .. '\n'):gmatch('(.-)\n') do lines[#lines + 1] = ascii(plain(ln)) end
    local w = 0
    for _, ln in ipairs(lines) do w = math.max(w, tw(ln)) end
    local h
    w, h = w + 12, #lines * LH + 8
    local ws = windower.get_windower_settings()
    local sw, sh = ws.x_res / f_scale, ws.y_res / f_scale
    local lx, ly = to_lua(mx), to_lua(my)
    local tx, ty = lx + 16, ly + 20
    if tx + w > sw then tx = lx - w - 8 end
    if ty + h > sh then ty = ly - h - 8 end
    local b = L.new()
    b:rect(tx, ty, tx + w, ty + h, '0C0E16EB')
    b:rect(tx, ty, tx + w, ty + 1, '6E6E78FF')
    b:rect(tx, ty + h - 1, tx + w, ty + h, '6E6E78FF')
    b:rect(tx, ty, tx + 1, ty + h, '6E6E78FF')
    b:rect(tx + w - 1, ty, tx + w, ty + h, '6E6E78FF')
    for i, ln in ipairs(lines) do b:text(tx + 6, ty + 4 + (i - 1) * LH, ln, 'EBEBEBFF') end
    tip_state = text
    layer(LAYER_TIP, b:out())
end

-- The panel's size, in mouse space.
function display.size()
    if not geom.w then return nil end
    return to_mouse(geom.w), to_mouse(geom.h)
end

------------------------------------------------------------------------------------------
-- Party window: a second frame, docked to the right of the main one or wherever it was dragged
-- (S.party_window_x / _y, mouse space). model = { title, text, lines, chars } or nil to hide.
------------------------------------------------------------------------------------------

function display.party_render(model)
    if not (model and shown and metrics and geom.w and state == 'live') then
        pw.shown = false
        layer(LAYER_PARTY, nil)
        return
    end
    local cw = metrics.cw
    local z = sizes()
    local x, y = geom.x + geom.w + 6, geom.y
    if S.party_window_docked == false then
        x, y = math.floor(to_lua(S.party_window_x)), math.floor(to_lua(S.party_window_y))
    end
    local W = math.floor(model.chars * cw + 2 * PAD)
    local H = geom.h
    pw.model, pw.geom, pw.shown = model, { x = x, y = y, w = W, h = H }, true
    local b = L.new()
    b:window(x, y, W, H, ascii(plain(model.title)))
    text_block(b, x + PAD, y + TOP, model.text, cw, z.lines + 1)
    layer(LAYER_PARTY, b:out())
end

function display.party_destroy() layer(LAYER_PARTY, nil) pw = { shown = false } end

function display.party_hit(mx, my)
    local g = pw.shown and pw.geom
    if not g then return false end
    mx, my = to_lua(mx), to_lua(my)
    return mx >= g.x and mx <= g.x + g.w and my >= g.y - 12 and my <= g.y + g.h
end

-- In mouse space.
function display.party_geom()
    local g = pw.geom
    if g then return to_mouse(g.x), to_mouse(g.y), to_mouse(g.w), to_mouse(g.h) end
end

function display.party_refresh()
    if pw.shown and pw.model then display.party_render(pw.model) end
end

------------------------------------------------------------------------------------------
-- Nexus: where the windows are, in window pixels with room for the frame's title.
------------------------------------------------------------------------------------------

function display.nexus_rects(box)
    local out = {}
    if not (shown and geom.w) then return out end
    out[#out + 1] = box(geom.x, geom.y, geom.w, geom.h, f_scale)
    if pw.shown and pw.geom then
        local g = pw.geom
        out[#out + 1] = box(g.x, g.y, g.w, g.h, f_scale)
    end
    return out
end

return display
