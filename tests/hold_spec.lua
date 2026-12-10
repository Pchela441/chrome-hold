-- Behavioral tests of the filter state machine; no OBS or graphics device needed.
-- Run from the project root: ./tools/Invoke-Lua.ps1 -Script ./tests/hold_spec.lua
-- These mocks do not validate SWIG bindings, GPU output, cursor capture or video.
local total = 0
local function eq(actual, expected, message)
    assert(actual == expected, (message or 'values differ') .. ': expected ' ..
        tostring(expected) .. ', got ' .. tostring(actual))
end

local function fixture(title, auto_arm)
    title = title or 'Test page - Google Chrome'
    local env = {time = 1000000000, renders = 0, draws = {}, logs = {}, hotkeys = {},
        screenshot_requests = 0, clipboard_attempts = 0, clipboard_ok = true,
        screenshot = 'previous.png', begin_ok = true, effect_pass = {}}
    env.fg = {key = 'hwnd-A:100', title = title}
    env.parent = {width = 1280, height = 720, flags = 0, id = 'window_capture'}
    local encoded_title = title:gsub('#', '#22'):gsub(':', '#3A')
    env.parent.settings = {cursor = false, client_area = false, priority = 1,
        window = encoded_title .. ':Chrome_WidgetWin_1:chrome.exe'}
    env.target = env.parent
    env.context = {enabled = true}
    local obs = {
        LOG_INFO = 1, OBS_SOURCE_TYPE_FILTER = 2, OBS_SOURCE_VIDEO = 4,
        OBS_SOURCE_CUSTOM_DRAW = 8, OBS_SOURCE_ASYNC = 16,
        GS_RGBA = 20, GS_ZS_NONE = 21, OBS_EFFECT_SOLID = 22,
        OBS_EFFECT_DEFAULT = 23, GS_BLEND_ONE = 24, GS_BLEND_ZERO = 25,
        GS_CLEAR_COLOR = 26, OBS_FRONTEND_EVENT_SCREENSHOT_TAKEN = 27,
    }
    local noop = function() end
    obs.calldata_create = function() return {} end
    obs.calldata_destroy = noop
    obs.obs_source_get_proc_handler = function(source) return source end
    obs.proc_handler_call = function(_, _, data)
        data.hooked = env.hooked ~= false
        data.title = env.hooked_title or (env.fg and env.fg.title)
        data.class, data.executable = 'Chrome_WidgetWin_1', 'chrome.exe'
        return true
    end
    obs.calldata_bool = function(data, name) return data[name] end
    obs.calldata_string = function(data, name) return data[name] end
    obs.script_log = function(_, text) env.logs[#env.logs + 1] = text end
    obs.obs_frontend_recording_active = function() return env.recording == true end
    obs.obs_frontend_recording_start = function()
        assert(not env.active and not env.in_render, 'Recording must start outside a graphics render')
        env.recording = not env.async_recording_start
        env.record_starts = (env.record_starts or 0) + 1
        env.record_start_frame = env.data.front.frame
        env.record_start_cursor = env.data.front.cursor
    end
    obs.obs_frontend_recording_stop = function()
        assert(not env.in_render, 'Recording must stop outside a graphics render')
        env.recording = false
        env.record_stops = (env.record_stops or 0) + 1
    end
    obs.os_gettime_ns = function() return env.time end
    obs.obs_source_enabled = function(source) return source.enabled end
    obs.obs_filter_get_parent = function() return env.parent end
    obs.obs_filter_get_target = function() return env.target end
    obs.obs_source_get_unversioned_id = function(source) return source.id end
    obs.obs_source_get_settings = function(source) return source.settings end
    obs.obs_data_get_bool = function(data, key) return data[key] == true end
    obs.obs_data_get_string = function(data, key) return data[key] or '' end
    obs.obs_data_get_int = function(data, key) return data[key] or 0 end
    obs.obs_data_release = noop
    obs.obs_source_get_base_width = function(source) return source.width end
    obs.obs_source_get_base_height = function(source) return source.height end
    obs.obs_source_get_output_flags = function(source) return source.flags end
    obs.obs_frontend_get_last_screenshot = function() return env.screenshot end
    obs.obs_frontend_take_source_screenshot = function(source)
        eq(source, env.parent, 'screenshot uses the filtered parent')
        env.screenshot_requests = env.screenshot_requests + 1
    end
    obs.obs_enter_graphics, obs.obs_leave_graphics = noop, noop
    local texture_id = 0
    obs.gs_texrender_create = function()
        texture_id = texture_id + 1
        return {id = texture_id}
    end
    obs.gs_texrender_destroy = function(texture) texture.destroyed = true end
    obs.gs_texrender_reset = function(texture) texture.frame, texture.cursor = nil, nil end
    obs.gs_texrender_begin = function(texture, width, height)
        if not env.begin_ok then return false end
        env.active = texture
        texture.width, texture.height = width, height
        return true
    end
    local capture = function(source)
        eq(source, env.target, 'only the target is captured')
        env.renders = env.renders + 1
        assert(env.active, 'capture needs an active render texture')
        env.active.frame = env.renders
    end
    obs.obs_source_default_render, obs.obs_source_video_render = capture, capture
    obs.gs_texrender_end = function(texture)
        eq(texture, env.active, 'end matches begin')
        env.active = nil
    end
    obs.gs_texrender_get_texture = function(texture) return texture end
    obs.gs_blend_state_push, obs.gs_blend_state_pop = noop, noop
    obs.gs_blend_function, obs.gs_clear, obs.gs_ortho = noop, noop, noop
    obs.vec4 = function() return {} end
    obs.vec4_set = function(color, r, g, b, a) color.r, color.g, color.b, color.a = r, g, b, a end
    obs.vec4_zero = function(color) color.r, color.g, color.b, color.a = 0, 0, 0, 0 end
    obs.obs_get_base_effect = function(effect) return effect end
    obs.gs_effect_get_param_by_name = function(_, name) return name end
    obs.gs_effect_set_vec4 = function(_, color) env.color = color end
    obs.gs_effect_set_float = noop
    obs.gs_effect_set_texture_srgb = noop
    obs.gs_framebuffer_srgb_enabled = function() return env.srgb == true end
    obs.gs_enable_framebuffer_srgb = function(value) env.srgb = value end
    obs.gs_effect_loop = function(effect)
        if env.effect_pass[effect] then env.effect_pass[effect] = nil; return false end
        env.effect_pass[effect] = true; return true
    end
    obs.gs_draw_sprite = function(texture, _, width, height)
        env.draws[#env.draws + 1] = {black = texture == nil, color = env.color,
            frame = texture and texture.frame, width = width, height = height}
    end
    obs.obs_hotkey_register_frontend = function(name, _, callback)
        env.hotkeys[name:match('%.(.*)$')] = callback
        return name
    end
    obs.obs_data_get_array = function() return {} end
    obs.obs_data_has_user_value = function() return false end
    obs.obs_data_create_from_json = function() return {} end
    obs.obs_hotkey_load, obs.obs_data_array_release = noop, noop
    obs.obs_frontend_add_event_callback = function(callback) env.event = callback end
    obs.obs_frontend_remove_event_callback = noop
    obs.timer_add = function(callback) env.poll = callback end
    obs.timer_remove = noop
    obs.obs_register_source = function(info) env.info = info end
    setmetatable(obs, {__index = function(_, key) error('Unexpected OBS API: ' .. key) end})
    obslua = obs
    package.loaded.win_guard = {foreground = function() return env.fg end, close = function() end}
    package.loaded.frontend_helpers = {get_last_screenshot = function() return env.screenshot end}
    package.loaded.cursor_overlay = {
        new = function() return {} end,
        draw = function()
            if env.cursor_ok == false then return nil, 'mock cursor failure' end
            assert(env.active, 'Cursor must be drawn inside the new frame texture')
            env.active.cursor = true
            return true
        end,
        destroy = function() end
    }
    package.loaded.clipboard = {set_png = function(path)
        eq(path, 'new.png', 'clipboard receives completed PNG')
        env.clipboard_attempts = env.clipboard_attempts + 1
        return env.clipboard_ok, 'mock clipboard busy'
    end}
    assert(loadfile('scripts/chrome_hold.lua'))()
    script_load({auto_arm = auto_arm == true})
    env.data = env.info.create({}, env.context)
    function env:stable()
        self.poll()
        self.time = self.time + 400000000
        self.poll()
    end
    function env:arm()
        self:stable()
        self.hotkeys.resume(true)
        eq(self.data.frozen, false, 'safe target arms')
    end
    function env:render()
        self.info.video_tick(self.data)
        self.in_render = true
        self.info.video_render(self.data)
        self.in_render = false
        return self.draws[#self.draws]
    end
    function env:last_draw() return self.draws[#self.draws] end
    function env:close()
        self.info.destroy(self.data)
        script_unload()
    end
    return env
end

local function test(name, callback)
    callback()
    total = total + 1
    print('PASS ' .. name)
end

test('initial output is opaque black without reading the target', function()
    local e = fixture()
    local draw = e:render()
    eq(draw.black, true)
    eq(draw.color.r, 0); eq(draw.color.g, 0); eq(draw.color.b, 0); eq(draw.color.a, 1)
    eq(e.renders, 0)
    eq(e.data.frozen, true)
    e:close()
end)

test('hold preserves the latest completed frame and stops capture', function()
    local e = fixture(); e:arm(); e:render(); e:render()
    eq(e:last_draw().frame, 2)
    e.hotkeys.freeze(true)
    for _ = 1, 4 do eq(e:render().frame, 2) end
    eq(e.renders, 2)
    eq(e.data.frozen, true)
    e:close()
end)

test('multiple renders in one tick capture exactly once', function()
    local e = fixture(); e:arm(); e:render()
    for _ = 1, 4 do e.info.video_render(e.data) end
    eq(e.renders, 1)
    eq(e:last_draw().frame, 1)
    e:close()
end)

test('GPU begin failure holds the previous texture', function()
    local e = fixture(); e:arm(); e:render()
    e.begin_ok = false
    eq(e:render().frame, 1)
    eq(e.renders, 1)
    eq(e.data.frozen, true)
    e:close()
end)

test('held frame keeps its dimensions when the source becomes empty or resizes', function()
    local e = fixture(); e:arm(); e:render(); e.hotkeys.freeze(true)
    e.target.width, e.target.height = 0, 0
    local draw = e:render()
    eq(draw.frame, 1); eq(draw.width, 1280); eq(draw.height, 720)
    e.target.width, e.target.height = 800, 600
    draw = e:render()
    eq(draw.frame, 1); eq(draw.width, 1280); eq(draw.height, 720)
    eq(e.renders, 1)
    e:close()
end)

test('unsafe foreground automatically holds before the next capture', function()
    local e = fixture(); e:arm(); e:render(); e.fg = nil
    eq(e:render().frame, 1)
    eq(e.renders, 1); eq(e.data.frozen, true)
    e:close()
end)

test('different HWND with the same title cannot resume the pinned filter', function()
    local e = fixture(); e:arm(); e:render()
    e.fg = {key = 'hwnd-B:100', title = 'Test page - Google Chrome'}
    e:render(); e:stable(); e.hotkeys.resume(true)
    eq(e.data.frozen, true); eq(e.renders, 1)
    e:close()
end)

test('screenshot pending blocks explicit resume', function()
    local e = fixture(); e:arm(); e:render(); e.hotkeys.freeze(true)
    e:stable(); e.hotkeys.resume(true)
    eq(e.screenshot_requests, 1)
    eq(e.data.frozen, true)
    eq(e:render().frame, 1); eq(e.renders, 1)
    e:close()
end)

test('clipboard retry exhaustion leaves the frame held', function()
    local e = fixture(); e:arm(); e:render(); e.hotkeys.freeze(true)
    e.poll(); e.screenshot = 'new.png'
    e.event(obslua.OBS_FRONTEND_EVENT_SCREENSHOT_TAKEN)
    e.clipboard_ok = false
    for _ = 1, 21 do e.poll() end
    eq(e.clipboard_attempts, 20)
    eq(e.data.pending, nil); eq(e.data.frozen, true)
    eq(e:render().frame, 1); eq(e.renders, 1)
    e:close()
end)

test('class-priority matching is rejected', function()
    local e = fixture(); e.parent.settings.priority = 0
    e:stable(); e.hotkeys.resume(true)
    eq(e.data.frozen, true); eq(e.renders, 0)
    e:close()
end)

test('OBS encoded hash and colon in selected title can arm', function()
    local e = fixture('Test #22: page - Google Chrome')
    e:arm(); e:render(); eq(e.renders, 1)
    e:close()
end)

test('changing capture selection while live holds before reading it', function()
    local e = fixture(); e:arm(); e:render()
    e.parent.settings.window = 'Other page:Chrome_WidgetWin_1:chrome.exe'
    eq(e:render().frame, 1)
    eq(e.renders, 1); eq(e.data.frozen, true)
    e:close()
end)

test('capture hooked to a different title is held before capture', function()
    local e = fixture(); e:arm(); e:render()
    e.hooked_title = 'Other Chrome'
    eq(e:render().frame, 1); eq(e.renders, 1); eq(e.data.frozen, true)
    e:close()
end)

test('unhooked source cannot resume', function()
    local e = fixture(); e.hooked = false; e:stable(); e.hotkeys.resume(true)
    eq(e.data.frozen, true); eq(e.renders, 0)
    e:close()
end)

test('cursor rendering failure keeps the last complete frame', function()
    local e = fixture(); e:arm(); e:render(); e.cursor_ok = false
    eq(e:render().frame, 1); eq(e.data.frozen, true)
    e:close()
end)

test('cold record shortcut waits for stable focus and the first complete cursor frame', function()
    local e = fixture()
    e.hotkeys.record(true); eq(e.recording, nil); eq(e.data.record_pending.stage, 'focus')
    e.poll(); e.time = e.time + 300000000; e.poll()
    eq(e.data.frozen, true); eq(e.recording, nil)
    e.time = e.time + 100000000; e.poll()
    eq(e.data.frozen, false); eq(e.data.record_pending.stage, 'frame'); eq(e.recording, nil)
    e:render(); eq(e.recording, nil, 'render must not invoke recording_start')
    e.poll(); eq(e.recording, true); eq(e.record_start_frame, 1); eq(e.record_start_cursor, true)
    e.poll(); eq(e.record_starts, 1, 'running recording must not be restarted')
    e:close()
end)

test('record from an automatic startup hold replaces the stale cursorless frame', function()
    local e = fixture(nil, true); e:stable(); e:render()
    eq(e.data.have, true)
    e.data.front.cursor = false -- Reproduce the reported early startup cache.
    local chosen = e.fg
    e.fg = nil; e:render(); eq(e.data.frozen, true)
    e.fg = chosen
    e.hotkeys.record(true); e.poll()
    eq(e.recording, nil); eq(e.data.record_pending.stage, 'focus')
    e.time = e.time + 400000000; e.poll()
    eq(e.data.record_pending.stage, 'frame'); eq(e.recording, nil)
    e:render(); e.poll()
    eq(e.recording, true); eq(e.record_start_frame, 2); eq(e.record_start_cursor, true)
    e:close()
end)

test('cached frames and elapsed focus time never substitute for a fresh render', function()
    local e = fixture(); e:arm(); e:render()
    e.hotkeys.record(true); e.poll()
    eq(e.data.record_pending.stage, 'frame')
    for _ = 1, 5 do e.time = e.time + 100000000; e.poll() end
    eq(e.recording, nil); eq(e.record_starts, nil)
    e.time = e.time + 5000000000; e.poll()
    eq(e.data.record_pending, nil); eq(e.data.frozen, true); eq(e.record_starts, nil)
    e:close()
end)

test('wrong foreground window cannot queue recording from an existing safe cache', function()
    local e = fixture(); e:arm(); e:render()
    e.fg = {key = 'hwnd-B:100', title = e.fg.title}
    e.hotkeys.record(true); e.poll()
    eq(e.data.record_pending, nil); eq(e.record_starts, nil); eq(e.data.frozen, true)
    e:close()
end)

test('focus loss after a fresh render cancels recording before the start call', function()
    local e = fixture(); e:stable(); e.hotkeys.record(true); e.poll(); e:render()
    e.fg = nil; e.poll()
    eq(e.record_starts, nil); eq(e.data.record_pending, nil); eq(e.data.frozen, true)
    e:close()
end)

test('cursor failure while preparing recording preserves the old frame and cancels', function()
    local e = fixture(); e:arm(); e:render()
    e.hotkeys.record(true); e.poll(); e.cursor_ok = false
    eq(e:render().frame, 1)
    e.poll(); eq(e.record_starts, nil); eq(e.data.record_pending, nil); eq(e.data.frozen, true)
    e:close()
end)

test('GPU begin failure while preparing recording cancels before start', function()
    local e = fixture(); e:stable(); e.hotkeys.record(true); e.poll(); e.begin_ok = false
    e:render(); e.poll()
    eq(e.record_starts, nil); eq(e.data.record_pending, nil); eq(e.data.frozen, true)
    e:close()
end)

test('capture settings changed while the record request waits cancel it', function()
    local e = fixture(); e:stable(); e.hotkeys.record(true); e.poll()
    e.parent.settings.window = 'Another title:Chrome_WidgetWin_1:chrome.exe'
    e.poll(); eq(e.data.record_pending, nil); eq(e.record_starts, nil); eq(e.data.frozen, true)
    e:close()
end)

test('record shortcut pressed again cancels a queued start', function()
    local e = fixture(); e.hotkeys.record(true); eq(e.data.record_pending.stage, 'focus')
    e.hotkeys.record(true); e:stable(); e:render(); e.poll()
    eq(e.data.record_pending, nil); eq(e.record_starts, nil); eq(e.data.frozen, true)
    e:close()
end)

test('record shortcut also cancels a start request before OBS acknowledges it', function()
    local e = fixture(); e.async_recording_start = true
    e:stable(); e.hotkeys.record(true); e.poll(); e:render(); e.poll()
    eq(e.recording, false); eq(e.record_starts, 1); eq(e.data.record_pending.stage, 'starting')
    e.hotkeys.record(true); e.poll()
    eq(e.data.record_pending, nil); eq(e.record_stops, 1); eq(e.record_starts, 1); eq(e.data.frozen, true)
    e:close()
end)

test('an externally started recording clears the queue without auto-resuming', function()
    local e = fixture(nil, true); e.hotkeys.record(true); e.recording = true
    e:stable(); e:render()
    eq(e.data.record_pending, nil); eq(e.data.frozen, true); eq(e.renders, 0); eq(e.record_starts, nil)
    e.poll(); e:render(); eq(e.renders, 0, 'auto_arm must remain blocked while recording is active')
    e:close()
end)

test('render failure cancels an unacknowledged start and defers stopping until poll', function()
    local e = fixture(); e.async_recording_start = true
    e:stable(); e.hotkeys.record(true); e.poll(); e:render(); e.poll()
    eq(e.data.record_pending.stage, 'starting'); eq(e.recording, false)
    e.cursor_ok = false; e:render()
    eq(e.data.record_pending, nil); eq(e.record_stops, nil, 'render must not call frontend stop')
    -- A late OBS acknowledgement must still be stopped by the cancellation.
    e.recording = true; e.poll()
    eq(e.record_stops, 1); eq(e.recording, false); eq(e.data.frozen, true)
    e:close()
end)

test('starting timeout cancels a late acknowledgement rather than reviving the queue', function()
    local e = fixture(); e.async_recording_start = true
    e:stable(); e.hotkeys.record(true); e.poll(); e:render(); e.poll()
    e.time = e.time + 5000000000; e.poll()
    eq(e.data.record_pending, nil); eq(e.data.frozen, true)
    e.recording = true; e.poll()
    eq(e.record_stops, 1); eq(e.recording, false); eq(e.record_starts, 1)
    e:close()
end)

test('cold recording waits for WGC initialization within its bounded request', function()
    local e = fixture(); e.hooked = false; e.hotkeys.record(true); e:stable()
    eq(e.data.record_pending.stage, 'focus'); eq(e.record_starts, nil)
    e.hooked = true; e.poll(); e:render(); e.poll()
    eq(e.recording, true); eq(e.record_start_cursor, true)
    e:close()
end)

test('stop recording works in any focus and does not resume a held frame', function()
    local e = fixture(); e:stable(); e.hotkeys.record(true); e.poll(); e:render(); e.poll()
    e.fg = nil; e:render(); eq(e.data.frozen, true)
    e.context.enabled = false; e.hotkeys.record(true)
    eq(e.recording, false); eq(e.record_stops, 1); eq(e.data.frozen, true); eq(e.data.record_pending, nil)
    e:close()
end)

test('screenshot or explicit hold cancels a queued recording start', function()
    local e = fixture(); e:arm(); e:render(); e.hotkeys.record(true); e.poll()
    e.hotkeys.freeze(true); e.poll()
    eq(e.record_starts, nil); eq(e.data.record_pending, nil); eq(e.data.frozen, true)
    e:close()
end)

print(string.format('%d hold state tests passed (mock OBS; video still requires testing)', total))
