-- Wheel-only skip hint. The radio plugin owns the controls; this script draws only.
local UI = require("ui_kit")
local Draw = require("ui_kit_draw")
local Look = require("ui_kit_look")

local shown = false
local age = 1
local alpha = 0
local pad_kind = "none"
local radio_pad_kind = 0
local update_version = 0
local song_title = ""
local song_artist = ""
local time = 0
local first_j = -10
local first_l = -10
local wheel_control_held = false

vise.events.on("pear_radio:wheel_hint", function(state)
    if type(state) == "table" then
        shown = state.show == true
        radio_pad_kind = tonumber(state.pad) or 0
        update_version = tonumber(state.update) or 0
    elseif type(state) == "string" then
        shown = string.find(state, '"show":true', 1, true) ~= nil
        radio_pad_kind = tonumber(string.match(state, '"pad":(%d+)')) or 0
        update_version = tonumber(string.match(state, '"update":(%d+)')) or 0
    end
    age = 0
end)

vise.events.on("pear_phone:state", function(state)
    if type(state) ~= "table" then return end
    song_title = if type(state.title) == "string" then state.title else ""
    song_artist = if type(state.artist) == "string" then state.artist else ""
end)

local function outlined(text: string, x: number, y: number, cap: number, a: number)
    local size = Draw.cap_size(cap, "heavy")
    local o = Look.hints.outline * cap / Look.hints.cap
    local tr = Look.hints.tracking
    local oc = Look.colors.outline
    local edge = { oc[1], oc[2], oc[3], (oc[4] or 1) * a }
    for _, d in ipairs({ { -o, -o }, { o, -o }, { -o, o }, { o, o },
        { 0, -o }, { 0, o }, { -o, 0 }, { o, 0 } }) do
        Draw.text(text, x + d[1], y + d[2], { size = size, face = "heavy",
            color = edge, align = "center", capline = true, tracking = tr })
    end
    Draw.text(text, x, y, { size = size, face = "heavy",
        color = { 255, 255, 255, a }, align = "center", capline = true, tracking = tr })
end

local function trigger(name: string, playstation: boolean, keyboard: boolean, x: number, mid: number, a: number): number
    local h = 25
    if keyboard then
        local w = 26
        Draw.frame(x, mid - h / 2, w, h, 1.5, { 255, 255, 255, a })
        Draw.text(if name == "left" then "J" else "L", x + w / 2, mid - h * 0.25,
            { size = Draw.cap_size(15, "heavy"), face = "heavy",
              color = { 255, 255, 255, a }, align = "center", capline = true })
        return w
    end
    if not playstation then
        local icon = if name == "left" then "btn_lt" else "btn_rt"
        local w, ih = Draw.button_size(icon, h)
        Draw.icon(icon, x, mid - ih / 2, w, ih, { 255, 255, 255, a })
        return w
    end
    -- The UI kit has Xbox trigger icons but no PlayStation L2/R2 image.
    -- Draw the same controller-button shape with the correct PlayStation label.
    local w, ih = 32, 21
    local ink = { 28, 28, 33, a }
    local face = { 249, 249, 249, a }
    Draw.round_rect(x, mid - ih / 2, w, ih, ih * 0.3, ink)
    Draw.round_rect(x + 1.4, mid - ih / 2 + 1.4, w - 2.8, ih - 2.8, ih * 0.24, face)
    Draw.text(if name == "left" then "L2" else "R2", x + w / 2, mid - ih * 0.36,
        { size = Draw.cap_size(14, "heavy"), face = "heavy", color = ink, align = "center", capline = true })
    return w
end

UI.hud(function(dt: number)
    -- The game wheel flag alone can stay set while the control is held.
    -- Match RadioVolume's gate and hide immediately when the control is released.
    local visible = shown and age <= 0.4 and wheel_control_held
    if visible then alpha = math.min(1, alpha + dt / 0.15)
    else alpha = 0 end
    if alpha <= 0 then return end

    -- Place each hint against the song block's measured edge. Volume
    -- (y=318..370) and karaoke (y=398..449) stay clear below this row.
    local playstation = pad_kind == "dualsense" or pad_kind == "dualshock"
        or (pad_kind ~= "xbox" and radio_pad_kind == 2)
    local keyboard = radio_pad_kind == 0
    local cx = Draw.width() / 2
    local title_w = Draw.measure(song_title, Draw.cap_size(22, "heavy"), "heavy")
    local artist_w = Draw.measure(song_artist, Draw.cap_size(17, "heavy"), "heavy")
    local half = math.min(math.max(175, title_w / 2, artist_w / 2), Draw.width() * 0.33)
    local gap = 14
    local cap = 15
    local size = Draw.cap_size(cap, "heavy")
    local prev_w = Draw.measure("x2 PREV", size, "heavy")
    local next_w = Draw.measure("x2 NEXT", size, "heavy")
    local icon_w = if keyboard then 26 elseif playstation then 32
        else select(1, Draw.button_size("btn_lt", 25))
    local inner_gap = 7
    local left_x = cx - half - gap - icon_w - inner_gap - prev_w
    local right_x = cx + half + gap
    local mid = 252
    trigger("left", playstation, keyboard, left_x, mid, alpha)
    outlined("x2 PREV", left_x + icon_w + inner_gap + prev_w / 2, mid - cap / 2, cap, alpha)
    trigger("right", playstation, keyboard, right_x, mid, alpha)
    outlined("x2 NEXT", right_x + icon_w + inner_gap + next_w / 2, mid - cap / 2, cap, alpha)
    if update_version > 0 then
        local major = math.floor(update_version / 10000)
        local minor = math.floor(update_version / 100) % 100
        local patch = update_version % 100
        local notice = "PEAR MUSIC v" .. tostring(major) .. "." .. tostring(minor) .. "." .. tostring(patch) .. " AVAILABLE"
        local instruction = "CLOSE GAME, RUN PEAR MUSIC UPDATE.CMD"
        local right = Draw.width() - 32
        local width = math.max(Draw.measure(notice, Draw.cap_size(14, "heavy"), "heavy"),
            Draw.measure(instruction, Draw.cap_size(11, "heavy"), "heavy")) + 28
        Draw.round_rect(right - width, 160, width, 49, 7, { 18, 18, 23, alpha * 0.55 })
        Draw.text(notice, right - 14, 171,
            { size = Draw.cap_size(14, "heavy"), face = "heavy", color = {255,255,255,alpha},
              align = "right", capline = true })
        Draw.text(instruction, right - 14, 190,
            { size = Draw.cap_size(11, "heavy"), face = "heavy", color = {218,218,224,alpha},
              align = "right", capline = true })
    end
end)

vise.on_tick(function(dt: number)
    local step = math.max(0, dt)
    time += step
    age += step
    wheel_control_held = vise.input.pad_is_down("DPAD_LEFT") or vise.input.is_down("Q")
    if age > 0.4 then shown = false end
    if shown then pad_kind = vise.input.pad_type() end
    if shown and age <= 0.4 and wheel_control_held and radio_pad_kind == 0 then
        if vise.input.just_pressed("J") then
            if time - first_j <= 0.45 then
                vise.events.emit("pear_phone:command", "wheel_previous")
                first_j = -10
            else first_j = time end
        end
        if vise.input.just_pressed("L") then
            if time - first_l <= 0.45 then
                vise.events.emit("pear_phone:command", "wheel_next")
                first_l = -10
            else first_l = time end
        end
    else
        first_j, first_l = -10, -10
    end
    UI.tick(dt)
end)
