-- Mock graphics/coordinates plus real Win32 bitmap extraction. No input is
-- injected, no OBS graphics startup, no clipboard or application UI changes.
local ffi = require('ffi')
assert(ffi.os == 'Windows', 'Requires Windows LuaJIT')
local original_load = ffi.load
local function pointer(n) return ffi.cast('void *', n) end
local state = {x = 300, y = 250, cursor = pointer(11), showing = true, creates = 0,
    attempts = 0, destroys = 0, extracts = 0, srgb = false, matrices = 0, blends = 0, draws = 0, texture_seq = 100}
local user = {
    LoadCursorW = function() return pointer(10) end,
    GetCursorInfo = function(info)
        if state.fail == 'cursor' then return 0 end
        assert(info.cbSize == ffi.sizeof('OBSChromeCursorInfo'))
        info.flags, info.hCursor = state.showing and 1 or 0, state.cursor
        return 1
    end,
    GetPhysicalCursorPos = function(point) point.x, point.y = state.x, state.y; return 1 end,
}
local dwm = {DwmGetWindowAttribute = function(_, attribute, rect)
    assert(attribute == 9)
    if state.fail == 'bounds' then return -1 end
    rect.left, rect.top, rect.right, rect.bottom = 100, 50, 900, 650
    return 0
end}
local gfx = {
    gs_texture_create = function(width, height, format, levels, layers, flags)
        assert(width > 0 and height > 0 and format == 5 and levels == 1 and layers[0] ~= nil and flags == 0)
        state.attempts = state.attempts + 1
        if state.fail == 'texture' or state.attempts == state.fail_at then return nil end
        state.creates = state.creates + 1
        state.texture_seq = state.texture_seq + 1
        return pointer(state.texture_seq)
    end,
    gs_texture_destroy = function() state.destroys = state.destroys + 1 end,
    obs_get_base_effect = function(id) assert(id == 0); return pointer(1) end,
    gs_effect_get_param_by_name = function(_, name) assert(name == 'image' or name == 'multiplier'); return pointer(2) end,
    gs_effect_set_texture_srgb = function() end,
    gs_effect_set_float = function(_, value) assert(value == 1) end,
    gs_effect_loop = function()
        if state.zero_pass == 'primary' and not state.inverse_pass then return false end
        if state.zero_pass == 'inverse' and state.inverse_pass then return false end
        if state.pass then state.pass = false; return false end
        state.pass = true; return true
    end,
    gs_draw_sprite = function(_, flags, width, height)
        if state.fail == 'draw' then error('mock GPU draw error') end
        assert(flags == 0 and width > 0 and height > 0)
        state.draws = state.draws + 1
    end,
    gs_matrix_push = function() state.matrices = state.matrices + 1 end,
    gs_matrix_pop = function() state.matrices = state.matrices - 1 end,
    gs_matrix_translate3f = function(x, y) state.draw_x, state.draw_y = x, y end,
    gs_blend_state_push = function() state.blends = state.blends + 1 end,
    gs_blend_state_pop = function() state.blends = state.blends - 1 end,
    gs_enable_blending = function(value) assert(value == true) end,
    gs_blend_function_separate = function(source, dest, alpha_source, alpha_dest)
        assert((source == 1 or source == 7) and dest == 5 and alpha_source == 1 and alpha_dest == 5)
        state.inverse_pass = source == 7
    end,
    gs_framebuffer_srgb_enabled = function() return state.srgb end,
    gs_enable_framebuffer_srgb = function(value) state.srgb = value end,
}
ffi.load = function(name)
    return ({user32 = user, gdi32 = {}, dwmapi = dwm, obs = gfx})[name] or error(name)
end
local loaded, overlay = pcall(dofile, 'scripts/cursor_overlay.lua')
ffi.load = original_load
assert(loaded, overlay)
overlay.extract = function(_, cursor)
    state.extracts = state.extracts + 1
    if state.fail == 'extract' or (state.fail == 'requested_extract' and cursor == pointer(15)) then
        return nil, 'Cursor bitmap is fully transparent'
    end
    return {width = 32, height = 32, hotspot_x = 2, hotspot_y = 3,
        pixels = ffi.new('uint8_t[4096]'), inverse = ffi.new('uint8_t[4096]'),
        inverse_pixels = (cursor == pointer(12) or cursor == pointer(14)) and 20 or 0, opaque_pixels = 100}
end
-- Exercise real first-call paths: no initial nil-window/default-arrow draw may
-- prime the effect or cached shape before the first inside-window cursor.
for _, cursor in ipairs({pointer(11), pointer(12)}) do
    state.cursor, state.showing, state.x, state.y = cursor, true, 300, 250
    local cold = assert(overlay.new())
    local before_draws = state.draws
    assert(overlay.draw(cold, pointer(99), 800, 600))
    assert(cold.frames == 1 and cold.last_x == 200 and cold.last_y == 200 and cold.shape == cursor,
        'Cold inside-window draw must use the current native cursor immediately')
    assert(state.draws - before_draws == (cursor == pointer(12) and 2 or 1),
        'Cold draw must render every primary/inversion layer')
    assert(state.matrices == 0 and state.blends == 0 and state.srgb == false)
    overlay.destroy(cold)
end
for _, failed_layer in ipairs({'primary', 'inverse'}) do
    state.cursor, state.x, state.y = pointer(12), 300, 250
    state.zero_pass, state.pass = failed_layer, false
    local cold = assert(overlay.new())
    local before_draws = state.draws
    local ok, reason = overlay.draw(cold, pointer(99), 800, 600)
    assert(ok == nil and reason:find(failed_layer .. ' effect produced no draw passes', 1, true),
        'A zero-pass layer must fail instead of publishing a cursorless frame')
    assert(cold.frames == 0 and cold.last_x == nil and cold.last_y == nil,
        'Failed cold rendering must not advance committed cursor state')
    assert(state.draws - before_draws == (failed_layer == 'inverse' and 1 or 0))
    assert(state.matrices == 0 and state.blends == 0 and state.srgb == false,
        'Zero-pass failures must restore graphics state')
    state.zero_pass, state.pass = nil, false
    assert(overlay.draw(cold, pointer(99), 800, 600) and cold.frames == 1,
        'A later complete draw must recover without counting the failed attempt')
    overlay.destroy(cold)
end
state.cursor, state.x, state.y = pointer(11), 300, 250
local s = assert(overlay.new())
assert(overlay.draw(s, nil, 800, 600))
assert(s.last_x == 400 and s.last_y == 300 and s.shape == pointer(10), 'Initial arrow must be centered')
assert(overlay.draw(s, pointer(99), 800, 600))
assert(s.last_x == 200 and s.last_y == 200 and state.draw_x == 198 and state.draw_y == 197)
local unchanged_allocations, unchanged_extracts = state.creates, state.extracts
for _ = 1, 100 do assert(overlay.draw(s, pointer(99), 800, 600)) end
assert(state.creates == unchanged_allocations and state.extracts == unchanged_extracts, 'Unchanged shape must allocate no GDI/GPU resources')
state.x, state.y, state.cursor = 1100, 900, pointer(12)
assert(overlay.draw(s, pointer(99), 800, 600))
assert(s.last_x == 200 and s.last_y == 200 and s.shape == pointer(11), 'Outside pointer must retain both position and shape')
state.x, state.y = 500, 300
assert(overlay.draw(s, pointer(99), 800, 600))
assert(s.shape == pointer(12) and s.inversion ~= nil and s.last_x == 400 and s.last_y == 250)
assert(state.matrices == 0 and state.blends == 0 and state.srgb == false)
state.showing, state.cursor = false, pointer(13)
assert(overlay.draw(s, pointer(99), 800, 600))
assert(s.shape == pointer(12), 'Hidden pointer must retain visible cached cursor')
for _, failure in ipairs({'bounds', 'cursor', 'draw'}) do
    state.fail = failure
    local result, reason = overlay.draw(s, pointer(99), 800, 600)
    assert(result == nil and type(reason) == 'string', failure)
    assert(state.matrices == 0 and state.blends == 0 and state.srgb == false, 'Graphics state must be restored')
    state.pass = false
end
state.fail = nil
state.showing, state.cursor, state.fail = true, pointer(15), 'requested_extract'
assert(overlay.draw(s, pointer(99), 800, 600))
assert(s.fallback_kind == 'system-arrow' and s.opaque_pixels > 0)
state.cursor, state.fail = pointer(13), 'extract'
assert(overlay.draw(s, pointer(99), 800, 600))
assert(s.fallback_kind == 'classic-arrow' and s.opaque_pixels > 0 and s.cursor_width == 24)
local fallback_extracts, fallback_creates = state.extracts, state.creates
for _ = 1, 59 do assert(overlay.draw(s, pointer(99), 800, 600)) end
assert(state.extracts == fallback_extracts and state.creates == fallback_creates, 'Fallback retry must be rate limited')
assert(overlay.draw(s, pointer(99), 800, 600))
assert(state.extracts > fallback_extracts and s.fallback_kind == 'classic-arrow', 'Retry should refresh an unchanged transparent cursor')
state.fail = nil
for _ = 1, 60 do assert(overlay.draw(s, pointer(99), 800, 600)) end
assert(s.fallback_kind == 'native' and s.shape == pointer(13), 'Same-handle native cursor restoration must end fallback mode')
local previous_texture, previous_shape = s.texture, s.shape
state.cursor, state.fail = pointer(16), 'texture'
assert(overlay.draw(s, pointer(99), 800, 600) == nil)
assert(s.texture == previous_texture and s.shape == previous_shape, 'Failed GPU allocation must retain the old textures')
state.fail, state.cursor, state.fail_at = nil, pointer(14), state.attempts + 2
assert(overlay.draw(s, pointer(99), 800, 600) == nil, 'Partial two-texture allocation must fail closed')
assert(s.texture == previous_texture and s.shape == previous_shape)
state.fail_at = nil
local original_error, logged_errors = error, 0
_G.error = function() logged_errors = logged_errors + 1 end -- OBS hook_error simulation
local failed, failure_reason = overlay.draw(s, pointer(99), 0, 0)
_G.error = original_error
assert(failed == nil and failure_reason:find('Invalid cursor output dimensions', 1, true))
assert(logged_errors == 0, 'Failures must unwind with builtin assert, never call OBS logging-only error()')
overlay.destroy(s); overlay.destroy(s)
assert(s.destroyed and s.texture == nil and state.destroys == state.creates)
assert(overlay.draw(s, pointer(99), 800, 600) == nil)
print('PASS cursor mock: coordinates/hotspots, outside/hidden retention, inversion, resource reuse, transparent-cursor fallbacks, OBS error-hook regression, GPU failures/cleanup')

-- Bind real Win32 APIs and replace only graphics, which must remain unused.
ffi.load = function(name)
    if name == 'obs' then return gfx end -- Graphics remain mocked; Win32 extraction is real.
    return original_load(name)
end
local real_loaded, native = pcall(dofile, 'scripts/cursor_overlay.lua')
ffi.load = original_load
assert(real_loaded, native)
local native_state = assert(native.new())
local real_user, kernel = original_load('user32'), original_load('kernel32')
ffi.cdef[[
void * __stdcall GetCurrentProcess(void);
uint32_t __stdcall GetGuiResources(void *, uint32_t);
]]
local process = kernel.GetCurrentProcess()
local image, image_reason = native.extract(native_state)
if image then assert(image.width > 0 and image.height > 0 and image.opaque_pixels > 0)
else assert(image_reason:find('fully transparent', 1, true), image_reason) end
local initial_gdi, initial_user = real_user.GetGuiResources(process, 0), real_user.GetGuiResources(process, 1)
local transparent = 0
for _ = 1, 15 do
    for _, id in ipairs({32512, 32513, 32515, 32649}) do -- arrow, I-beam, cross, hand
        local cursor = real_user.LoadCursorW(nil, ffi.cast('const uint16_t *', id))
        local bitmap, reason = native.extract(native_state, cursor)
        if bitmap then
            assert(bitmap.width > 0 and bitmap.height > 0 and bitmap.opaque_pixels > 0)
            assert(bitmap.hotspot_x < bitmap.width and bitmap.hotspot_y < bitmap.height)
        else
            -- Remote desktop/custom cursor utilities can replace even stock
            -- system cursors with transparent handles. This is a valid fallback
            -- input, not a successful cursor bitmap.
            assert(reason:find('fully transparent', 1, true), reason)
            transparent = transparent + 1
        end
    end
end
collectgarbage('collect')
assert(real_user.GetGuiResources(process, 0) <= initial_gdi, 'GDI objects leaked during cursor extraction')
assert(real_user.GetGuiResources(process, 1) <= initial_user, 'USER objects leaked during cursor extraction')
assert(native.draw(native_state, nil, 800, 600))
assert(native_state.opaque_pixels > 0, 'Native extraction/fallback must always produce a visible cursor')
if not image then assert(native_state.fallback_kind == 'classic-arrow') end
native.destroy(native_state)
print('PASS native cursor extraction/fallback: 60 arrow/I-beam/cross/hand extractions, ' .. transparent ..
    ' transparent system handles, visible final cursor, no GDI/USER leaks; graphics mocked, no input/UI calls')
