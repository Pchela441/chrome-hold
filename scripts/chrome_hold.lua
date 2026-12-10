-- Chrome Hold, SDR prototype. Render strategy follows OBS gpu-delay.c.
-- SPDX-License-Identifier: GPL-2.0-or-later
local obs = obslua
local bit = require('bit')
local guard = require('win_guard')
local clipboard = require('clipboard')
local frontend = require('frontend_helpers')
local cursor_overlay = require('cursor_overlay')
local instances = {}
local hotkeys = {}
local auto_arm = false
local stop_cancelled_start = false
local STABLE_NS = 350000000
local RECORD_START_TIMEOUT_NS = 5000000000

local function log(message)
    obs.script_log(obs.LOG_INFO, '[Chrome Hold] ' .. message)
end
local function observe_focus(d, fg, now)
    if fg and d.focus and fg.key == d.focus.key then
        d.focus = fg
    else
        d.focus, d.focus_since = fg, now
    end
end
local function cancel_record_start(d, reason)
    local request = d.record_pending
    if not request then return end
    d.record_pending = nil
    -- hold() can run inside video_render. Defer frontend work until poll(),
    -- after the current graphics render has completely unwound.
    if request.stage == 'starting' then stop_cancelled_start = true end
    log('RECORDING START cancelled: ' .. reason)
end
local function hold(d, reason)
    cancel_record_start(d, reason)
    d.frozen = true
    if d.status ~= reason then d.status = reason; log(reason) end
end
local function single()
    local found
    for d in pairs(instances) do
        if obs.obs_source_enabled(d.context) then
            if found then log('ERROR: enable exactly one Chrome Hold filter'); return nil end
            found = d
        end
    end
    if not found then log('ERROR: no enabled Chrome Hold filter') end
    return found
end
local function source_ok(d)
    local parent = obs.obs_filter_get_parent(d.context)
    if not parent or obs.obs_source_get_unversioned_id(parent) ~= 'window_capture' then
        return nil, 'ERROR: attach to Window Capture only'
    end
    local settings = obs.obs_source_get_settings(parent)
    local cursor = obs.obs_data_get_bool(settings, 'cursor')
    local client = obs.obs_data_get_bool(settings, 'client_area')
    local window = obs.obs_data_get_string(settings, 'window')
    local priority = obs.obs_data_get_int(settings, 'priority')
    obs.obs_data_release(settings)
    if cursor or client then return nil, 'ERROR: disable source Capture Cursor and Client Area; filter draws its own cursor' end
    -- OBS 33.0.1 WINDOW_PRIORITY_TITLE=1 (CLASS=0, EXE=2).
    if priority ~= 1 then return nil, 'ERROR: select exact window-title match priority' end
    local title, class, exe = window:match('^(.-):(.-):(.*)$')
    if not title or class ~= 'Chrome_WidgetWin_1' or exe:lower() ~= 'chrome.exe' then
        return nil, 'ERROR: select a Google Chrome window'
    end
    title = title:gsub('#3A', ':'):gsub('#22', '#')
    return parent, title, window
end
local function capture_matches(parent, fg)
    local data = obs.calldata_create()
    local ok = obs.proc_handler_call(obs.obs_source_get_proc_handler(parent), 'get_hooked', data)
    local matches = ok and obs.calldata_bool(data, 'hooked')
        and obs.calldata_string(data, 'title') == fg.title
        and obs.calldata_string(data, 'class') == 'Chrome_WidgetWin_1'
        and (obs.calldata_string(data, 'executable') or ''):lower() == 'chrome.exe'
    obs.calldata_destroy(data)
    return matches
end
local function resume(pressed)
    if not pressed then return end
    local d = single()
    if not d then return end
    d.status = nil -- Report each explicit resume failure, even if unchanged.
    if d.pending then log('WAIT: screenshot/clipboard is still pending'); return end
    local parent, title, signature = source_ok(d)
    if not parent then hold(d, title); return end
    local fg = guard.foreground()
    if not fg or not d.focus or fg.key ~= d.focus.key or obs.os_gettime_ns() - d.focus_since < STABLE_NS then
        hold(d, 'WAIT: focus the selected Chrome window for 350 ms, then press resume'); return
    end
    if (d.bound and d.bound ~= fg.key) or (not d.bound and title ~= fg.title) then
        hold(d, 'ERROR: foreground Chrome is not the selected/pinned window'); return
    end
    if d.signature and d.signature ~= signature then
        hold(d, 'ERROR: capture target changed; remove/re-add filter to rebind'); return
    end
    if not capture_matches(parent, fg) then
        hold(d, 'WAIT: Window Capture is not hooked to this Chrome'); return
    end
    local target = obs.obs_filter_get_target(d.context)
    if not target or obs.obs_source_get_base_width(target) == 0 or obs.obs_source_get_base_height(target) == 0 then
        hold(d, 'ERROR: target is unavailable'); return
    end
    d.bound, d.signature = fg.key, signature
    d.frozen, d.processed, d.status = false, false, 'LIVE'
    log('LIVE: selected Chrome window pinned; freeze BEFORE leaving Chrome')
end
local function freeze(pressed)
    if not pressed then return end
    local d = single()
    if not d then return end
    hold(d, d.have and 'HELD: last completed frame retained' or 'HELD: no frame yet; output stays black')
    if not d.have or d.pending then return end
    if not obs.obs_frontend_take_source_screenshot then
        log('ERROR: this OBS lacks screenshot API; frame remains held'); return
    end
    d.pending = {stage = 'request', started = obs.os_gettime_ns()}
end
local function toggle_recording(pressed)
    if not pressed then return end
    if obs.obs_frontend_recording_active() then
        stop_cancelled_start = false
        for d in pairs(instances) do d.record_pending = nil end
        obs.obs_frontend_recording_stop(); log('RECORDING STOP requested'); return
    end
    for d in pairs(instances) do
        if d.record_pending then
            cancel_record_start(d, 'shortcut pressed again')
            hold(d, 'HELD: recording start cancelled')
            return
        end
    end
    if stop_cancelled_start then log('WAIT: cancelled recording start is stopping'); return end
    local d = single()
    if not d then return end
    if d.pending then log('WAIT: screenshot/clipboard is still pending'); return end
    local parent, title, signature = source_ok(d)
    if not parent then hold(d, title); return end
    local fg = guard.foreground()
    if not fg or (d.bound and d.bound ~= fg.key) or (not d.bound and title ~= fg.title) then
        hold(d, 'ERROR: focus the selected Chrome window before starting recording'); return
    end
    if d.signature and d.signature ~= signature then
        hold(d, 'ERROR: capture target changed; remove/re-add filter to rebind'); return
    end
    local now = obs.os_gettime_ns()
    observe_focus(d, fg, now)
    -- Keep the previous frame visible while focus settles, but never start a
    -- recording from that cache. A new complete browser+cursor frame is required.
    d.frozen = true
    d.record_pending = {stage = 'focus', started = now, key = fg.key, signature = signature}
    log('RECORDING START queued: waiting for stable Chrome and a fresh cursor frame')
end
local function poll_record_start(d, now, fg)
    local request = d.record_pending
    if not request then return end
    -- Another OBS command may have started recording. Do not resume or otherwise
    -- change the live/held state once a recording is already running.
    if obs.obs_frontend_recording_active() then d.record_pending = nil; return end
    if now - request.started >= RECORD_START_TIMEOUT_NS then
        hold(d, 'HELD: recording start timed out; press Ctrl+Alt+0 to retry'); return
    end
    if single() ~= d or not fg or fg.key ~= request.key then
        hold(d, 'HELD: recording start cancelled because the selected Chrome lost focus'); return
    end
    local parent, title, signature = source_ok(d)
    if not parent or signature ~= request.signature or (d.bound and d.bound ~= request.key) then
        hold(d, 'HELD: recording start cancelled because capture settings changed'); return
    end
    if d.pending then hold(d, 'HELD: recording start cancelled by screenshot'); return end
    if request.stage == 'focus' then
        if now - d.focus_since < STABLE_NS then return end
        -- WGC can still be initializing on a cold launch. Wait within the same
        -- bounded request rather than requiring another key press.
        local target = obs.obs_filter_get_target(d.context)
        if not capture_matches(parent, fg) or not target or
            obs.obs_source_get_base_width(target) == 0 or obs.obs_source_get_base_height(target) == 0 then return end
        resume(true)
        if d.record_pending == request and not d.frozen then
            request.stage, request.after_frame = 'frame', d.frame_serial
        end
    elseif request.stage == 'frame' then
        if d.frozen or not capture_matches(parent, fg) then
            hold(d, 'HELD: recording start cancelled because capture is unavailable'); return
        end
        if d.have and d.frame_serial > request.after_frame then
            request.stage = 'starting'
            obs.obs_frontend_recording_start()
            log('RECORDING START requested after a fresh browser and cursor frame')
        end
    end
end
local function poll()
    if stop_cancelled_start then
        stop_cancelled_start = false
        obs.obs_frontend_recording_stop()
        log('RECORDING STOP requested for a cancelled start')
    end
    local now, fg = obs.os_gettime_ns(), guard.foreground()
    for d in pairs(instances) do
        observe_focus(d, fg, now)
        if auto_arm and not d.bound and not d.record_pending and not obs.obs_frontend_recording_active()
            and fg and now - d.focus_since >= STABLE_NS then
            local parent, title = source_ok(d)
            if parent and title == fg.title and capture_matches(parent, fg) then
                resume(true)
                if d.bound then auto_arm = false end
            end
        end
        poll_record_start(d, now, fg)
        local p = d.pending
        if p then
            if now - p.started > 10000000000 then
                d.pending = nil; log('ERROR: screenshot/clipboard timeout; frame remains held')
            elseif p.stage == 'request' then
                local parent = obs.obs_filter_get_parent(d.context)
                if parent then
                    local path, err = frontend.get_last_screenshot()
                    if path == nil then
                        d.pending = nil; log('ERROR: screenshot path helper unavailable: ' .. tostring(err))
                    else
                        p.previous = path
                        p.stage = 'waiting'
                        obs.obs_frontend_take_source_screenshot(parent)
                    end
                else d.pending = nil; log('ERROR: source removed; frame remains held') end
            elseif p.stage == 'clipboard' then
                local ok, err = clipboard.set_png(p.path)
                if ok then
                    d.pending = nil; log('READY: PNG saved and image copied; frame remains held')
                else
                    p.attempts = (p.attempts or 0) + 1
                    if p.attempts >= 20 then
                        d.pending = nil; log('ERROR: PNG saved, clipboard failed: ' .. tostring(err))
                    end
                end
            end
        end
    end
end
local function frontend_event(event)
    if event ~= obs.OBS_FRONTEND_EVENT_SCREENSHOT_TAKEN then return end
    local path = frontend.get_last_screenshot()
    for d in pairs(instances) do
        local p = d.pending
        if p and p.stage == 'waiting' and path and path ~= '' and path ~= p.previous then
            if path:lower():match('%.png$') then p.path, p.stage = path, 'clipboard'
            else d.pending = nil; log('ERROR: screenshot is not SDR PNG; frame remains held') end
        end
    end
end

local info = {id = 'chrome_hold_filter_v1', type = obs.OBS_SOURCE_TYPE_FILTER, output_flags = obs.OBS_SOURCE_VIDEO}
info.get_name = function() return 'Chrome Hold (SDR)' end
info.create = function(settings, source)
    obs.obs_enter_graphics()
    local front = obs.gs_texrender_create(obs.GS_RGBA, obs.GS_ZS_NONE)
    local back = obs.gs_texrender_create(obs.GS_RGBA, obs.GS_ZS_NONE)
    local cursor = cursor_overlay.new()
    obs.obs_leave_graphics()
    local d = {context = source, front = front, back = back, cursor = cursor, frozen = true,
        have = false, width = 1920, height = 1080, processed = false, focus_since = 0, frame_serial = 0}
    instances[d] = true
    log('HELD: initial black frame; focus selected Chrome and press resume to arm')
    return d
end
info.destroy = function(d)
    cancel_record_start(d, 'source removed')
    instances[d] = nil
    obs.obs_enter_graphics()
    obs.gs_texrender_destroy(d.front)
    obs.gs_texrender_destroy(d.back)
    cursor_overlay.destroy(d.cursor)
    obs.obs_leave_graphics()
end
info.get_width = function(d) return d.width end
info.get_height = function(d) return d.height end
info.video_tick = function(d) d.processed = false end

local function draw(d)
    if not d.have then
        local effect = obs.obs_get_base_effect(obs.OBS_EFFECT_SOLID)
        local color = obs.vec4(); obs.vec4_set(color, 0, 0, 0, 1)
        obs.gs_effect_set_vec4(obs.gs_effect_get_param_by_name(effect, 'color'), color)
        while obs.gs_effect_loop(effect, 'Solid') do obs.gs_draw_sprite(nil, 0, d.width, d.height) end
        return
    end
    local tex = obs.gs_texrender_get_texture(d.front)
    local effect = obs.obs_get_base_effect(obs.OBS_EFFECT_DEFAULT)
    local previous = obs.gs_framebuffer_srgb_enabled()
    obs.gs_enable_framebuffer_srgb(true)
    obs.gs_effect_set_texture_srgb(obs.gs_effect_get_param_by_name(effect, 'image'), tex)
    obs.gs_effect_set_float(obs.gs_effect_get_param_by_name(effect, 'multiplier'), 1.0)
    while obs.gs_effect_loop(effect, 'Draw') do obs.gs_draw_sprite(tex, 0, d.width, d.height) end
    obs.gs_enable_framebuffer_srgb(previous)
end
info.video_render = function(d)
    if not d.frozen and not d.processed then
        local fg = guard.foreground()
        observe_focus(d, fg, obs.os_gettime_ns())
        local target, parent = obs.obs_filter_get_target(d.context), obs.obs_filter_get_parent(d.context)
        local configured, reason, signature = source_ok(d)
        if not configured or signature ~= d.signature then hold(d, 'HELD: capture settings changed; rebind required')
        elseif not fg or fg.key ~= d.bound then hold(d, 'HELD: foreground changed; explicit resume required')
        elseif not target or not parent then hold(d, 'HELD: target unavailable')
        elseif not capture_matches(parent, fg) then hold(d, 'HELD: capture target does not match pinned Chrome')
        else
            local w, h = obs.obs_source_get_base_width(target), obs.obs_source_get_base_height(target)
            if w == 0 or h == 0 then hold(d, 'HELD: target has no video')
            else
                obs.gs_texrender_reset(d.back)
                obs.gs_blend_state_push()
                obs.gs_blend_function(obs.GS_BLEND_ONE, obs.GS_BLEND_ZERO)
                if obs.gs_texrender_begin(d.back, w, h) then
                    local clear = obs.vec4(); obs.vec4_zero(clear)
                    obs.gs_clear(obs.GS_CLEAR_COLOR, clear, 0, 0)
                    obs.gs_ortho(0, w, 0, h, -100, 100)
                    local flags = obs.obs_source_get_output_flags(target)
                    if target == parent and bit.band(flags, bit.bor(obs.OBS_SOURCE_CUSTOM_DRAW, obs.OBS_SOURCE_ASYNC)) == 0 then
                        obs.obs_source_default_render(target)
                    else obs.obs_source_video_render(target) end
                    local cursor_ok, cursor_error = cursor_overlay.draw(d.cursor, fg.hwnd, w, h)
                    obs.gs_texrender_end(d.back)
                    if cursor_ok then
                        d.front, d.back = d.back, d.front
                        d.width, d.height, d.have = w, h, true
                        d.frame_serial = d.frame_serial + 1
                    else hold(d, 'HELD: cursor rendering failed: ' .. tostring(cursor_error)) end
                else hold(d, 'HELD: GPU render failed') end
                obs.gs_blend_state_pop()
            end
        end
        d.processed = true
    end
    draw(d)
end

function script_description()
    return 'Chrome Hold (SDR). Add this filter to ONE Chrome Window Capture, with Capture Cursor and Client Area OFF. Starts black/held. Ctrl+Alt+9: arm/resume in Chrome. Ctrl+Alt+8: hold + PNG + clipboard BEFORE switching. Ctrl+Alt+0: start/stop recording. Return to the same Chrome, wait 350 ms, then Ctrl+Alt+9. Uses number-row keys; Fn is not needed. Disable audio in your recording scene/profile. Do not remove/disable this filter while recording.'
end
function script_load(settings)
    auto_arm = obs.obs_data_get_bool(settings, 'auto_arm')
    local callbacks = {freeze = freeze, resume = resume, record = toggle_recording}
    for name, callback in pairs(callbacks) do
        local id = obs.obs_hotkey_register_frontend('chrome_hold.' .. name, 'Chrome Hold: ' .. name, callback)
        hotkeys[name] = id
        local array = obs.obs_data_get_array(settings, name)
        if obs.obs_data_has_user_value(settings, name) then obs.obs_hotkey_load(id, array)
        else
            local digit = name == 'freeze' and '8' or (name == 'resume' and '9' or '0')
            local defaults = obs.obs_data_create_from_json('{"bindings":[{"control":true,"alt":true,"key":"OBS_KEY_' .. digit .. '"}]}')
            local bindings = obs.obs_data_get_array(defaults, 'bindings')
            obs.obs_hotkey_load(id, bindings)
            obs.obs_data_array_release(bindings); obs.obs_data_release(defaults)
        end
        obs.obs_data_array_release(array)
    end
    obs.obs_frontend_add_event_callback(frontend_event)
    obs.timer_add(poll, 50)
end
function script_save(settings)
    for name, id in pairs(hotkeys) do
        local array = obs.obs_hotkey_save(id)
        obs.obs_data_set_array(settings, name, array)
        obs.obs_data_array_release(array)
    end
end
function script_unload()
    obs.timer_remove(poll)
    obs.obs_frontend_remove_event_callback(frontend_event)
    guard.close()
end
obs.obs_register_source(info)
