-- Optional Pear phone tile. The radio plugin owns playback; this script only handles UI input.
local phone = if vise.gameui then vise.gameui.phone else nil
local input = vise.input
local Native = vise.native
local Draw = require("ui_kit_draw")
local id, icon
local open = false
local lastLaunch = false
local playing = false
local clock, nextTry = 0, 0
local openedAt = -10
local shownDevice = nil
local songTitle = "Open Pear and start a playlist once"
local songArtist = ""
local positionMs, durationMs = 0, 0
local art = nil
local oldArt = {}
local pendingArt = nil
local currentArtHash = nil
local currentArtPath = nil
local closing = false
local blockUntil = 0
local target = { id = nil, entity = nil, original = nil, attached = false, confirmed = false, draws = 0, restoring = false, settle = nil }
local SCREEN_W, SCREEN_H = 690, 1206
local BLOCK = {
    0x911CB09E, 0x0DC15ADD, 0x6319DB71, 0x4403F97F, 0xB1DA5574, 0x05CA7C52,
    0xAD7FCC5B, 0x1AF81D9E, 0xA65EBAB4, 0x65F9EC5B, 0x82A9B758, 0xDEB34313,
    0x43DBF61F, 0x37933367, 0xC7B5340A, 0x308588E6, 0x22A3B800, 0x156F7119,
    0xD596CFB0, 0x771D6E13, 0x7C0162C0, 0x4CF871D0,
}

local function send(cmd)
    vise.events.emit("pear_phone:command", cmd)
end

local function call(name, signature, ...)
    return Native.call(name, signature, ...)
end

local function valid(handle)
    return type(handle) == "string" and Native.handle_valid(handle)
end

local function handset()
    local ped = call("PLAYER::PLAYER_PED_ID", "->h")
    if not valid(ped) then return nil end
    local model = call("MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED", "h->u32", ped)
    if type(model) ~= "number" or model == 0 then return nil end
    for _, name in { "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_RIGHT_HAND", "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_LEFT_HAND" } do
        local entity = call(name, "h->h", ped)
        if valid(entity) and call("ENTITY::GET_ENTITY_MODEL", "h->u32", entity) == model then
            return entity
        end
    end
    return nil
end

local function screen_of(entity)
    return call("HUD::_GET_ENTITY_RENDER_TARGET_ID", "h,i32->i32", entity, 0)
end

local function set_screen(entity, id)
    return call("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", entity, 0, id)
end

local function give_back()
    if not target.id then return true end
    if target.attached and valid(target.entity) then
        local now = screen_of(target.entity)
        if not target.restoring and (now == target.id or now == target.original or type(now) ~= "number" or now <= 0) then
            set_screen(target.entity, target.original)
            target.restoring = true
            now = screen_of(target.entity)
        end
        -- The game can put away or replace the handset during an outfit/headphone
        -- change. Its new home screen will never report the old render target ID.
        -- Wait only while our target is still on the handset in the player's hand.
        if target.restoring and now ~= target.original and now == target.id and handset() == target.entity then
            return false
        end
    end
    if not target.settle then target.settle = clock + 0.5; return false end
    if clock < target.settle then return false end
    call("GRAPHICS::_DEALLOCATE_RENDER_TARGET", "i32->", target.id)
    target = { id = nil, entity = nil, original = nil, attached = false, confirmed = false, draws = 0, restoring = false, settle = nil }
    return true
end

local function block_phone_controls()
    if not Native.available() then return end
    for _, control in BLOCK do
        call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, control, false)
    end
end

local function process_art()
    if not pendingArt then return end
    local change = pendingArt
    pendingArt = nil
    if change.hash == currentArtHash and change.path == currentArtPath then return end
    if change.hash == "0" then
        if art then table.insert(oldArt, art) end
        art = nil
        currentArtHash = "0"
        currentArtPath = ""
    elseif type(change.path) == "string" and string.match(change.hash, "^%x+$") and
        (change.path == "pear_phone/cover-" .. change.hash .. ".bmp" or
        change.path == "pear_phone/cover-hd-" .. change.hash .. ".bmp") then
        local name = "pear_cover_" .. change.hash .. (if string.find(change.path, "cover-hd-", 1, true) then "_hd" else "")
        local key, reason = vise.gameui.picture_load(change.path, name)
        if type(key) ~= "string" then
            vise.log("pear_phone: cover load failed: " .. tostring(reason))
            return
        end
        if art then table.insert(oldArt, art) end
        art = { key = key, name = name }
        currentArtHash = change.hash
        currentArtPath = change.path
    end
    while #oldArt > 2 do
        local old = table.remove(oldArt, 1)
        vise.gameui.picture_release(old.key)
    end
end

-- The phone mesh shows less than the full render target near its edges.
-- Keep the composition inside the visible handset area without shrinking the
-- render target or distorting square album art.
local UI_SCALE = 0.86
-- The visible phone glass is slightly left of the render target's midpoint.
local UI_X_BIAS = -36
local function ui_x(x) return SCREEN_W / 2 + UI_X_BIAS + (x - SCREEN_W / 2) * UI_SCALE end
local function ui_y(y) return 35 + y * UI_SCALE end
local function panel(x, y, w, h, radius, color)
    Draw.round_rect(ui_x(x), ui_y(y), w * UI_SCALE, h * UI_SCALE, radius * UI_SCALE, color)
end
local function cover_image(picture, x, y, w, h)
    Draw.image(picture, ui_x(x), ui_y(y), w * UI_SCALE, h * UI_SCALE)
end
local function text(value, x, y, size, color, bold, width, align, face, tracking)
    Draw.text(value, ui_x(x), ui_y(y), {
        size = size * UI_SCALE, color = color, bold = bold, face = face,
        tracking = if tracking then tracking * UI_SCALE else nil,
        max_width = if width then width * UI_SCALE else nil, align = align,
    })
end

local WHITE, MUTED, RED = {255,255,255,1}, {180,181,191,1}, {223,3,41,1}
local RED_DARK, RED_FRAME = {157,2,30,1}, {62,8,19,1}
local SURFACE, KEYCAP = {35,34,43,1}, {59,58,69,1}
local function paint_player()
    Draw.rect(0, 0, SCREEN_W, SCREEN_H, {0,0,0,1})
    Draw.rect(0, 0, SCREEN_W, 8, RED)
    panel(25, 25, 640, 112, 25, {24,23,31,1})
    if icon then
        cover_image({ key = icon, name = "pear_phone" }, 36, 44, 72, 72)
    else
        panel(36, 44, 72, 72, 36, RED)
    end
    text("PEAR MUSIC", 134, 36, 50, WHITE, false, 510, nil, "plain", 2)
    text("YOUR SOUNDTRACK", 135, 94, 21, MUTED, false, 480, nil, "plain", 1.5)
    panel(57, 150, 576, 576, 30, {27,26,34,1})
    panel(65, 158, 560, 560, 24, RED_FRAME)
    if art then
        cover_image(art, 85, 178, 520, 520)
    else
        panel(125, 218, 440, 440, 36, RED_DARK)
        text("PEAR", 345, 364, 76, WHITE, true, nil, "center")
    end
    text(if playing then "NOW PLAYING" else "PAUSED", 48, 741, 21, RED, true, 594)
    text(songTitle, 48, 774, 46, WHITE, true, 594)
    text(songArtist, 48, 835, 32, MUTED, false, 594)
    panel(48, 900, 594, 8, 4, {68,67,77,1})
    if durationMs > 0 then
        local progress = math.clamp(positionMs / durationMs, 0, 1)
        panel(48, 900, math.max(2, 594 * progress), 8, 4, RED)
        panel(48 + 594 * progress - 6, 897, 14, 14, 7, WHITE)
    end
    local function stamp(ms)
        local seconds = math.max(0, math.floor(ms / 1000))
        return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
    end
    text(stamp(positionMs), 48, 922, 23, MUTED, false, 160)
    text(if durationMs > 0 then stamp(durationMs) else "--:--", 642, 922, 23, MUTED, false, 160, "right")
    panel(48, 986, 178, 138, 22, SURFACE)
    panel(244, 986, 202, 138, 25, RED)
    panel(464, 986, 178, 138, 22, SURFACE)
    local ps = shownDevice == "playstation"
    local keyboard = shownDevice == "keyboard"
    panel(105, 1005, 64, 47, 12, KEYCAP)
    panel(521, 1005, 64, 47, 12, KEYCAP)
    text(if keyboard then "J" elseif ps then "L1" else "LB", 137, 1012, 27, WHITE, true, nil, "center")
    text(if keyboard then "L" elseif ps then "R1" else "RB", 553, 1012, 27, WHITE, true, nil, "center")
    if keyboard then
        panel(288, 1006, 114, 47, 12, RED_DARK)
        text("SPACE", 345, 1014, 23, WHITE, true, nil, "center")
    else
        panel(318, 1000, 54, 54, 27, RED_DARK)
        text(if ps then "X" else "A", 345, 1010, 31, WHITE, true, nil, "center")
    end
    text("PREVIOUS", 137, 1072, 20, WHITE, true, nil, "center")
    text(if playing then "PAUSE" else "PLAY", 345, 1067, 28, WHITE, true, nil, "center")
    text("NEXT", 553, 1072, 20, WHITE, true, nil, "center")
    panel(48, 1140, 158, 40, 14, {29,29,37,1})
    text(if keyboard then "ESC" elseif ps then "O" else "B", 63, 1148, 20, WHITE, true, 55)
    text("BACK", if keyboard then 116 else 99, 1148, 20, MUTED, true, 95)
end

local function render_handset(dt)
    if not Native.available() then error("game drawing is unavailable") end
    local entity = handset()
    if not entity then
        if not target.id and clock - openedAt < 1.5 then return end
        error("phone is not in the player's hand")
    end
    if target.entity and target.entity ~= entity then error("phone entity changed") end
    if not target.id then
        local id = call("GRAPHICS::_ALLOCATE_RENDER_TARGET", "i32,i32,i32,b->i32", SCREEN_W, SCREEN_H, 28, false)
        if type(id) ~= "number" or id <= 0 then error("render target unavailable") end
        target.id, target.entity = id, entity
    end
    if target.draws >= 3 then
        if not target.attached then
            local original = screen_of(entity)
            if type(original) ~= "number" or original <= 0 or original == target.id then
                error("original phone screen unavailable")
            end
            target.original, target.attached = original, true
            set_screen(entity, target.id)
        else
            local current = screen_of(entity)
            if current == target.id then
                if not target.confirmed then vise.log("pear_phone: player attached to handset screen") end
                target.confirmed = true
            elseif target.confirmed then error("game replaced phone screen") end
        end
    end
    local default = call("HUD::GET_DEFAULT_SCRIPT_RENDERTARGET_RENDER_ID", "->i32")
    Draw.begin_frame(dt)
    if Draw.backend() ~= "game" then Draw.end_frame(); error("game drawing backend unavailable") end
    local oldW, oldH = Draw.width(), Draw.height()
    Draw.set_screen(SCREEN_W, SCREEN_H)
    call("HUD::SET_TEXT_RENDER_ID", "i32->", target.id)
    local ok, reason = pcall(paint_player)
    call("HUD::SET_TEXT_RENDER_ID", "i32->", default)
    Draw.set_screen(oldW, oldH)
    Draw.end_frame()
    if not ok then error(reason) end
    target.draws += 1
end

local function begin_close()
    if not open then return end
    open = false
    closing = target.id ~= nil
    blockUntil = clock + 0.3
    shownDevice = nil
    send("close")
end

local function another_screen_owns_phone()
    if not (id and phone and phone.screen_state) then return false end
    local state = phone.screen_state()
    return type(state) == "table" and
        (state.native_overlay_busy == true or state.native_overlay_busy == 1) and
        state.overlay_token ~= id
end

local function claim_screen(active)
    if not (id and phone and phone.overlay_set) then return true end
    if active and another_screen_owns_phone() then return false end
    return phone.overlay_set(id, active, "Pear Music") == true
end

local function controller_device()
    local kind = if input.pad_type then input.pad_type() else "generic"
    if kind == "dualsense" or kind == "dualshock" then return "playstation" end
    if kind == "xbox" then return "xbox" end
    return "gamepad" -- the native reader may recognize a generic GameInput pad
end

vise.events.on("pear_phone:state", function(state)
    if type(state) == "table" then
        playing = state.playing == true
        if type(state.title) == "string" then songTitle = state.title end
        if type(state.artist) == "string" then songArtist = state.artist end
        positionMs = if type(state.position_ms) == "number" then state.position_ms else 0
        durationMs = if type(state.duration_ms) == "number" then state.duration_ms else 0
    end
end)
vise.events.on("pear_phone:art", function(change)
    if type(change) == "table" and type(change.hash) == "string" then pendingArt = change end
end)
vise.log("pear_phone: script loaded")

vise.on_tick(function(dt)
    clock += dt
    if closing then
        if clock < blockUntil then block_phone_controls() end
        local ok, done = pcall(give_back)
        if ok and done then closing = false
        elseif not ok then vise.log("pear_phone: restore failed: " .. tostring(done)); closing = false end
        return
    end
    local phoneShowing = phone and phone.is_open and phone.is_open() == true
    if open and (not phoneShowing or another_screen_owns_phone()) then
        begin_close()
        claim_screen(false)
        return
    end
    if phone and not id and clock >= nextTry and vise.gameui.available() then
        nextTry = clock + 15
        icon = icon or vise.gameui.picture_load("pear_phone/icon.png", "pear_phone")
        if icon then
            local added, reason = phone.app_add("pear_player", "Pear Music", icon)
            if type(added) == "number" then
                id = added
                vise.log("pear_phone: app registered as " .. tostring(id))
            else
                vise.log("pear_phone: app registration pending: " .. tostring(reason))
            end
        else
            vise.log("pear_phone: icon unavailable")
        end
    end
    local launched = id and phone.app_poll(id) == id
    local keyF8 = phoneShowing and input.just_pressed("F8")
    if not open and not launched and not keyF8 then
        lastLaunch = false
        return
    end
    local padA, padB = input.pad_just_pressed("A"), input.pad_just_pressed("B")
    local padLB, padRB = input.pad_just_pressed("LB"), input.pad_just_pressed("RB")
    local padNav = input.pad_just_pressed("DPAD_UP") or input.pad_just_pressed("DPAD_DOWN")
        or input.pad_just_pressed("DPAD_LEFT") or input.pad_just_pressed("DPAD_RIGHT")
    local keyEsc = input.just_pressed("ESCAPE")
    local keySpace, keyJ, keyL = input.just_pressed("SPACE"), input.just_pressed("J"), input.just_pressed("L")
    local keyEnter = input.just_pressed("ENTER")
    local usedDevice = nil
    if padA or padB or padLB or padRB or padNav then usedDevice = controller_device()
    elseif keyF8 or keyEsc or keySpace or keyJ or keyL or keyEnter then usedDevice = "keyboard" end
    if launched and not lastLaunch and not open then
        if claim_screen(true) then
            open = true
            openedAt = clock
            send("open")
        end
    end
    lastLaunch = launched == true
    if keyF8 then
        if open then
            begin_close()
            claim_screen(false)
        elseif claim_screen(true) then
            open = true
            openedAt = clock
            send("open")
        end
    end
    if not open then shownDevice = nil; return end
    block_phone_controls()
    process_art()
    if usedDevice and shownDevice ~= usedDevice then
        send("input_" .. usedDevice)
        shownDevice = usedDevice
    end
    if padB or keyEsc then
        begin_close()
        claim_screen(false)
    elseif clock - openedAt > 0.2 and (padA or keySpace) then
        send(if playing then "pause" else "play")
    elseif padLB or keyJ then
        send("previous")
    elseif padRB or keyL then
        send("next")
    end
    if open then
        local ok, reason = pcall(render_handset, dt)
        if not ok then
            vise.log("pear_phone: handset draw failed: " .. tostring(reason))
            begin_close()
            claim_screen(false)
        end
    end
end)
vise.on_unload(function(reason)
    if open then begin_close() end
    claim_screen(false)
    pcall(give_back)
    if art then pcall(vise.gameui.picture_release, art.key) end
    for _, old in oldArt do pcall(vise.gameui.picture_release, old.key) end
    if id and phone and reason ~= "shutdown" then phone.app_remove(id) end
    if icon and reason ~= "shutdown" then vise.gameui.picture_release(icon) end
end)
