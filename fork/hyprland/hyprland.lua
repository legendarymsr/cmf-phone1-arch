-- Hyprland (Lua config, Hyprland >= 0.55) for the CMF Phone 1 (nothing-tetris) on mainline 7.3.
-- Installed as ~/.config/hypr/hyprland.lua by fork/hyprland/install.sh.
-- Display: Samsung S6E8FC3X02 1080x2400 @ 120 Hz, portrait. GPU: Mali-G615 (panthor + Mesa).
-- Docs: https://wiki.hypr.land/configuring/

------------------
---- MONITOR ----
------------------
-- 1080 / 2 = 540 logical px wide, 2400 / 2 = 1200 logical px tall (crisp integer 2x).
-- Scale: 2.5 = larger UI, 2 = balanced, 1.8 = denser UI (more fits on screen).
hl.monitor({
    output   = "",
    mode     = "1080x2400@120",
    position = "0x0",
    scale    = 2,
})
-- If the panel ever refuses 1080x2400@120, use the preferred mode instead:
-- hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 2 })

-------------------
---- AUTOSTART ----
-------------------
hl.on("hyprland.start", function()
    hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP")
    hl.exec_cmd("systemctl --user import-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP")
    hl.exec_cmd("waybar")
    hl.exec_cmd("mako")
    -- On-screen keyboard, started hidden. tetris-toggle-osk shows/hides it.
    hl.exec_cmd("tetris-toggle-osk --start")
end)

-------------------------------
---- ENVIRONMENT VARIABLES ----
-------------------------------
hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("XDG_SESSION_TYPE", "wayland")
hl.env("XDG_SESSION_DESKTOP", "Hyprland")
hl.env("MOZ_ENABLE_WAYLAND", "1")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("GDK_BACKEND", "wayland,x11")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("CLUTTER_BACKEND", "wayland")
-- Native Mesa on panthor (no libhybris on 7.3)
hl.env("EGL_PLATFORM", "wayland")
-- Bigger touch targets for the cursor-less phone UI
hl.env("XCURSOR_SIZE", "28")
hl.env("HYPRCURSOR_SIZE", "28")

-----------------------
---- LOOK AND FEEL ----
-----------------------
-- Tokyo Night
local tn_bg      = "rgba(1a1b26ff)"
local tn_surface = "rgba(24283bff)"
local tn_blue    = "rgba(7aa2f7ff)"
local tn_purple  = "rgba(bb9af7ff)"

hl.config({
    general = {
        gaps_in  = 4,
        gaps_out = 6,
        border_size = 2,
        col = {
            active_border   = { colors = { tn_blue, tn_purple }, angle = 45 },
            inactive_border = tn_surface,
        },
        resize_on_border = true,
        allow_tearing    = false,
        layout = "dwindle",
    },

    decoration = {
        rounding       = 12,
        rounding_power = 2,
        active_opacity   = 1.0,
        inactive_opacity = 1.0,
        shadow = {
            enabled      = true,
            range        = 12,
            render_power = 3,
            color        = 0xaa0d0e17,
        },
        blur = {
            enabled = false, -- save GPU power on the phone
        },
    },

    animations = {
        enabled = true,
    },
})

hl.curve("easeOutQuint", { type = "bezier", points = { {0.23, 1}, {0.32, 1} } })
hl.animation({ leaf = "global",     enabled = true, speed = 6,    bezier = "easeOutQuint" })
hl.animation({ leaf = "windows",    enabled = true, speed = 4,    bezier = "easeOutQuint", style = "popin 90%" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 3,    bezier = "easeOutQuint", style = "slidevert" })

-- Portrait layout: a tall phone screen is higher than wide, so dwindle splits
-- top/bottom and windows stack vertically instead of forming narrow columns.
-- force_split = 2: the new window goes below (or right) of the current one.
hl.config({
    dwindle = {
        force_split    = 2,
        preserve_split = true,
    },
})

-- Workspaces 1-4 always exist so the dock buttons are always there.
for i = 1, 4 do
    hl.workspace_rule({ workspace = tostring(i), persistent = true })
end

hl.config({
    misc = {
        force_default_wallpaper = 0,    -- plain background, no anime wallpaper
        disable_hyprland_logo   = true,
        disable_splash_rendering = true,
        background_color        = tn_bg,
        -- Touching the screen wakes it again after the power key turned it off
        mouse_move_enables_dpms = true,
        key_press_enables_dpms  = false,
    },
})

---------------
---- INPUT ----
---------------
hl.config({
    input = {
        kb_layout  = "us",
        follow_mouse = 1,
        touchdevice = {
            enabled = true, -- FocalTech ft3519
        },
        touchpad = {
            natural_scroll = true,
            tap_to_click   = true,
        },
    },
})

-- Touch-drag a window to move it, when a mouse/touchpad is attached
hl.bind("SUPER + mouse:272", hl.dsp.window.drag(),   { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })

---------------------
---- KEYBINDINGS ----
---------------------
local terminal = "alacritty"
local menu     = "fuzzel"
local mainMod  = "SUPER"

hl.bind(mainMod .. " + Return", hl.dsp.exec_cmd(terminal))
hl.bind(mainMod .. " + D",      hl.dsp.exec_cmd(menu))
hl.bind(mainMod .. " + Q",      hl.dsp.window.close())
hl.bind(mainMod .. " + K",      hl.dsp.exec_cmd("tetris-toggle-osk"))
hl.bind(mainMod .. " + P",      hl.dsp.exec_cmd("tetris-power-menu"))
hl.bind(mainMod .. " + V",      hl.dsp.window.float({ action = "toggle" }))
hl.bind(mainMod .. " + F",      hl.dsp.window.fullscreen({ action = "toggle" }))
hl.bind(mainMod .. " + J",      hl.dsp.layout("togglesplit"))
hl.bind(mainMod .. " + SHIFT + E", hl.dsp.exit())

hl.bind(mainMod .. " + up",    hl.dsp.focus({ direction = "up" }))
hl.bind(mainMod .. " + down",  hl.dsp.focus({ direction = "down" }))
hl.bind(mainMod .. " + left",  hl.dsp.focus({ direction = "left" }))
hl.bind(mainMod .. " + right", hl.dsp.focus({ direction = "right" }))

for i = 1, 4 do
    hl.bind(mainMod .. " + " .. i,           hl.dsp.focus({ workspace = i }))
    hl.bind(mainMod .. " + SHIFT + " .. i,   hl.dsp.window.move({ workspace = i }))
end

-- Hardware keys. logind on this phone has HandlePowerKey=ignore, so Hyprland gets the power key.
-- Volume keys
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),      { locked = true, repeating = true })
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"),      { locked = true })

-- Power key, short press: screen off / on (DPMS). Not dispatched directly from the bind,
-- as the Hyprland docs warn; a short one-shot timer does it instead.
local function dpms_toggle()
    hl.timer(function()
        hl.dispatch(hl.dsp.dpms({ action = "toggle" }))
    end, { timeout = 300, type = "oneshot" })
end
hl.bind("XF86PowerOff", dpms_toggle, { locked = true })
-- Power key, long press: power menu
hl.bind("XF86PowerOff", hl.dsp.exec_cmd("tetris-power-menu"), { locked = true, long_press = true })
