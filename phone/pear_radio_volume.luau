-- Pear's radio-wheel volume display and input. Native radio code owns the game setting.
local UI = require("ui_kit")
local Draw = require("ui_kit_draw")
local Look = require("ui_kit_look")

local level = 0
local visible = false
local age = 1
local device = 0 -- 0 keyboard, 1 Xbox, 2 PlayStation
local alpha = 0

vise.events.on("pear_radio:volume", function(value)
    if type(value) == "table" then
        visible = value.show == true
        level = tonumber(value.level) or 0
        device = tonumber(value.pad) or 0
    elseif type(value) == "string" then
        visible = string.find(value, '"show":true', 1, true) ~= nil
        level = tonumber(string.match(value, '"level":(%d+)')) or 0
        device = tonumber(string.match(value, '"pad":(%d+)')) or 0
    end
    age = 0
end)

local function outlined(text: string, x: number, y: number, cap: number, opacity: number)
    local size = Draw.cap_size(cap, "heavy")
    local offset = Look.hints.outline * cap / Look.hints.cap
    local edge = Look.colors.outline
    local dark = { edge[1], edge[2], edge[3], (edge[4] or 1) * opacity }
    for _, d in ipairs({ {-1,-1}, {-1,0}, {-1,1}, {0,-1}, {0,1}, {1,-1}, {1,0}, {1,1} }) do
        Draw.text(text, x + d[1] * offset, y + d[2] * offset,
            { size = size, face = "heavy", color = dark, align = "center", capline = true,
              tracking = Look.hints.tracking })
    end
    Draw.text(text, x, y, { size = size, face = "heavy", color = {255,255,255,opacity},
        align = "center", capline = true, tracking = Look.hints.tracking })
end

local function prompt(up: boolean, x: number, opacity: number)
    local mid = 356
    if device == 0 then
        Draw.frame(x, mid - 10, 20, 20, 1.5, {255,255,255,opacity})
        Draw.shape("tri_down", x + 5.5, mid - 4.5, 9, 9,
            {255,255,255,opacity}, if up then 180 else nil)
    elseif device == 1 then
        local name = if up then "btn_y" else "btn_b"
        local w, h = Draw.button_size(name, 22)
        Draw.icon(name, x, mid - h / 2, w, h, {255,255,255,opacity})
    else
        local w = 22
        Draw.shape("circle", x, mid - 11, w, w, {28,28,33,opacity})
        Draw.shape("circle", x + 1.5, mid - 9.5, w - 3, w - 3, {249,249,249,opacity})
        if up then
            Draw.shape("tri_down", x + 5, mid - 5, 12, 11, {28,28,33,opacity}, 180)
        else
            Draw.shape("circle", x + 5, mid - 6, 12, 12, {28,28,33,opacity})
            Draw.shape("circle", x + 7, mid - 4, 8, 8, {249,249,249,opacity})
        end
    end
end

UI.hud(function(dt: number)
    local held = vise.input.pad_is_down("DPAD_LEFT") or vise.input.is_down("Q")
    local show = visible and age <= 0.4 and held
    if show then alpha = math.min(1, alpha + dt / 0.15) else alpha = 0 end
    if alpha <= 0 then return end

    local center = Draw.width() / 2
    outlined("VOLUME " .. tostring(level * 10) .. "%", center, 318, 17, alpha)
    local left = center - 101
    Draw.rect(left, 354.5, 202, 3, {120,120,120,alpha * 0.9})
    Draw.rect(left + level / 10 * 190, 353, 12, 6, {255,255,255,alpha})
    prompt(false, left - 39, alpha)
    prompt(true, left + 219, alpha)
end)

vise.on_tick(function(dt: number)
    age += math.max(0, dt)
    if age > 0.4 then visible = false end
    local pad_held = vise.input.pad_is_down("DPAD_LEFT")
    local key_held = vise.input.is_down("Q")
    if visible and age <= 0.4 and (pad_held or key_held) then
        local up_pad = pad_held and vise.input.pad_just_pressed("Y")
        local down_pad = pad_held and vise.input.pad_just_pressed("B")
        local up_key = key_held and vise.input.just_pressed("UP")
        local down_key = key_held and vise.input.just_pressed("DOWN")
        if up_pad or down_pad then
            local kind = vise.input.pad_type()
            vise.events.emit("pear_phone:command", if kind == "dualsense" or kind == "dualshock"
                then "input_playstation" else "input_xbox")
            vise.events.emit("pear_phone:command", if up_pad then "volume_up" else "volume_down")
        elseif up_key or down_key then
            vise.events.emit("pear_phone:command", "input_keyboard")
            vise.events.emit("pear_phone:command", if up_key then "volume_up" else "volume_down")
        end
    end
    UI.tick(dt)
end)
