-- Optional Pear phone tile. The radio plugin owns playback; this script only handles UI input.
local phone = if vise.gameui then vise.gameui.phone else nil
local input = vise.input
local id, icon
local open = false
local lastLaunch = false
local playing = false
local clock, nextTry = 0, 0
local openedAt = -10
local shownDevice = nil

local function controller_device()
    local kind = if input.pad_type then input.pad_type() else "generic"
    if kind == "dualsense" or kind == "dualshock" then return "playstation" end
    if kind == "xbox" then return "xbox" end
    return "gamepad" -- the native reader may recognize a generic GameInput pad
end

local function send(cmd)
    vise.events.emit("pear_phone:command", cmd)
end
vise.events.on("pear_phone:state", function(state)
    if type(state) == "table" then playing = state.playing == true end
end)
vise.log("pear_phone: script loaded")

vise.on_tick(function(dt)
    clock += dt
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
    local keyF8 = input.just_pressed("F8")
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
        open = true
        openedAt = clock
        send("open")
    end
    lastLaunch = launched == true
    if keyF8 then
        open = not open
        if open then openedAt = clock end
        send(if open then "open" else "close")
    end
    if not open then shownDevice = nil; return end
    if usedDevice and shownDevice ~= usedDevice then
        send("input_" .. usedDevice)
        shownDevice = usedDevice
    end
    if padB or keyEsc then
        open = false
        send("close")
        shownDevice = nil
    elseif clock - openedAt > 0.2 and (padA or keySpace) then
        send(if playing then "pause" else "play")
    elseif padLB or keyJ then
        send("previous")
    elseif padRB or keyL then
        send("next")
    end
end)
vise.on_unload(function(reason)
    if open then send("close") end
    if id and phone and reason ~= "shutdown" then phone.app_remove(id) end
    if icon and reason ~= "shutdown" then vise.gameui.picture_release(icon) end
end)
