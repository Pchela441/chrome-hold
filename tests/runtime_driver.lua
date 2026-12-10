-- Integration-test driver only. Do not load in a real recording collection.
-- Uses OBS public APIs only; no native focus/input/clipboard operations here.
-- Commands: <unique numeric id> <start|stop|record|resume|hold|screenshot|status|
-- retarget|restore|resize WIDTH HEIGHT|resetresize>.
-- Repeating the same ID is ignored. Every accepted command writes an ACK to
-- .runtime/obs-command-result.txt; start/stop/screenshot remain asynchronous.
local obs = obslua
local path = script_path() .. '../.runtime/obs-command.txt'
local result_path = script_path() .. '../.runtime/obs-command-result.txt'
local source_name, crop_name = 'Hold Test Chrome', '__ChromeHoldRuntimeCrop__'
local seen, release, original_window = {}, nil, nil

local function log(message)
    obs.script_log(obs.LOG_INFO, '[Hold runtime driver] ' .. message)
end
local function with_source(callback)
    local source = obs.obs_get_source_by_name(source_name)
    assert(source, 'test source is absent: ' .. source_name)
    local ok, result = pcall(callback, source)
    obs.obs_source_release(source)
    assert(ok, result)
    return result
end
local function restore(source)
    if not original_window then return 'no retarget to restore' end
    local settings = obs.obs_source_get_settings(source)
    obs.obs_data_set_string(settings, 'window', original_window)
    obs.obs_source_update(source, settings)
    obs.obs_data_release(settings)
    original_window = nil
    return 'original capture selection restored; explicit resume still required'
end
local function remove_crop(source)
    local filter = obs.obs_source_get_filter_by_name(source, crop_name)
    if filter then
        obs.obs_source_filter_remove(source, filter)
        obs.obs_source_release(filter)
    end
end
local function execute(command, arguments)
    if command == 'start' then
        assert(arguments == '', 'start takes no arguments')
        if not obs.obs_frontend_recording_active() then obs.obs_frontend_recording_start() end
        return 'recording start requested'
    elseif command == 'stop' then
        assert(arguments == '', 'stop takes no arguments')
        if obs.obs_frontend_recording_active() then obs.obs_frontend_recording_stop() end
        return 'recording stop requested'
    elseif command == 'resume' or command == 'hold' or command == 'record' then
        assert(arguments == '', 'hotkeys take no arguments')
        local combo = obs.obs_key_combination()
        combo.modifiers = obs.INTERACT_CONTROL_KEY + obs.INTERACT_ALT_KEY
        local key = command == 'resume' and '9' or (command == 'hold' and '8' or '0')
        combo.key = obs.obs_key_from_name('OBS_KEY_' .. key)
        assert(combo.key ~= obs.OBS_KEY_NONE, 'numeric hotkey lookup failed')
        obs.obs_hotkey_inject_event(combo, true)
        release = combo
        return 'Ctrl+Alt+' .. key .. ' injected'
    elseif command == 'screenshot' then
        assert(arguments == '', 'screenshot takes no arguments')
        return with_source(function(source)
            obs.obs_frontend_take_source_screenshot(source)
            return 'source screenshot requested; hold state unchanged'
        end)
    elseif command == 'status' then
        assert(arguments == '', 'status takes no arguments')
        return with_source(function(source)
            local settings = obs.obs_source_get_settings(source)
            local cursor = obs.obs_data_get_bool(settings, 'cursor')
            local priority = obs.obs_data_get_int(settings, 'priority')
            obs.obs_data_release(settings)
            return string.format('recording=%s source=%dx%d enabled=%s native_cursor=%s priority=%d retargeted=%s',
                tostring(obs.obs_frontend_recording_active()), obs.obs_source_get_width(source),
                obs.obs_source_get_height(source), tostring(obs.obs_source_enabled(source)),
                tostring(cursor), priority, tostring(original_window ~= nil))
        end)
    elseif command == 'retarget' then
        assert(arguments == '', 'retarget takes no arguments')
        return with_source(function(source)
            local settings = obs.obs_source_get_settings(source)
            if not original_window then original_window = obs.obs_data_get_string(settings, 'window') end
            obs.obs_data_set_string(settings, 'window', '__ChromeHoldMissingWindow__:Chrome_WidgetWin_1:chrome.exe')
            obs.obs_source_update(source, settings)
            obs.obs_data_release(settings)
            return 'capture selection replaced by a deliberately missing test title'
        end)
    elseif command == 'restore' then
        assert(arguments == '', 'restore takes no arguments')
        return with_source(restore)
    elseif command == 'resize' then
        local width, height = arguments:match('^(%d+) (%d+)$')
        width, height = tonumber(width), tonumber(height)
        assert(width and width >= 1 and width <= 8192 and height and height >= 1 and height <= 8192,
            'resize requires WIDTH HEIGHT in 1..8192')
        return with_source(function(source)
            local settings = obs.obs_data_create()
            obs.obs_data_set_bool(settings, 'relative', false)
            obs.obs_data_set_int(settings, 'cx', width)
            obs.obs_data_set_int(settings, 'cy', height)
            local filter = obs.obs_source_get_filter_by_name(source, crop_name)
            if filter then obs.obs_source_update(filter, settings)
            else
                filter = obs.obs_source_create_private('crop_filter', crop_name, settings)
                if filter then
                    obs.obs_source_filter_add(source, filter)
                    obs.obs_source_filter_set_order(source, filter, obs.OBS_ORDER_MOVE_BOTTOM)
                end
            end
            obs.obs_data_release(settings)
            assert(filter, 'OBS crop filter could not be created')
            obs.obs_source_release(filter)
            return string.format('synthetic target crop=%dx%d; this does not resize the OS window or DPI', width, height)
        end)
    elseif command == 'resetresize' then
        assert(arguments == '', 'resetresize takes no arguments')
        return with_source(function(source) remove_crop(source); return 'synthetic crop removed' end)
    end
    assert(false, 'unknown command: ' .. command)
end
local function tick()
    if release then obs.obs_hotkey_inject_event(release, false); release = nil end
    local file = io.open(path, 'r')
    if not file then return end
    local line = file:read('*l'); file:close()
    if not line then return end
    local id, command, arguments = line:match('^(%d+) (%a+)%s*(.-)%s*$')
    if not id or seen[id] then return end
    seen[id] = true
    local ok, result = pcall(execute, command, arguments)
    local message = id .. ' ' .. command .. ' ' .. (ok and 'OK ' or 'ERROR ') .. tostring(result)
    log(message)
    local output = io.open(result_path, 'w')
    if output then output:write(message, '\n'); output:close() end
end
local function frontend_event(event)
    if event == obs.OBS_FRONTEND_EVENT_SCREENSHOT_TAKEN then log('SCREENSHOT_TAKEN event') end
end
function script_load()
    for _, name in ipairs({'obs_get_source_by_name', 'obs_source_release', 'obs_frontend_recording_active',
        'obs_hotkey_inject_event', 'obs_key_from_name', 'obs_source_filter_set_order',
        'obs_source_create_private', 'obs_frontend_take_source_screenshot'}) do
        assert(type(obs[name]) == 'function', 'OBS API unavailable: ' .. name)
    end
    obs.obs_frontend_add_event_callback(frontend_event)
    obs.timer_add(tick, 100)
end
function script_unload()
    obs.timer_remove(tick)
    obs.obs_frontend_remove_event_callback(frontend_event)
    if release then obs.obs_hotkey_inject_event(release, false); release = nil end
    local source = obs.obs_get_source_by_name(source_name)
    if source then
        if original_window then restore(source) end
        remove_crop(source)
        obs.obs_source_release(source)
    end
end
function script_description()
    return 'Local integration driver — TEST COLLECTION ONLY. Uses Ctrl+Alt+0/8/9. Source: Hold Test Chrome.'
end
