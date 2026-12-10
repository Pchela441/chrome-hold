-- Windows cursor compositor for Chrome Hold. Graphics calls use native FFI
-- pointers exclusively; call draw/destroy inside the OBS graphics context.
-- OBS constants/API checked against obsproject/obs-studio tag 33.0.1.
local ffi = require('ffi')
local bit = require('bit')
local M = {}
if ffi.os ~= 'Windows' then
    function M.new() return nil, 'Cursor overlay requires Windows' end
    function M.draw() return nil, 'Cursor overlay requires Windows' end
    function M.extract() return nil, 'Cursor overlay requires Windows' end
    function M.destroy() end
    return M
end
if not pcall(ffi.typeof, 'OBSChromeCursorInfo') then
ffi.cdef[[
typedef struct { int32_t x, y; } OBSChromeCursorPoint;
typedef struct { int32_t left, top, right, bottom; } OBSChromeCursorRect;
typedef struct { uint32_t cbSize, flags; void *hCursor; OBSChromeCursorPoint ptScreenPos; } OBSChromeCursorInfo;
typedef struct { int fIcon; uint32_t xHotspot, yHotspot; void *hbmMask, *hbmColor; } OBSChromeCursorIconInfo;
typedef struct { int32_t bmType, bmWidth, bmHeight, bmWidthBytes; uint16_t bmPlanes, bmBitsPixel; void *bmBits; } OBSChromeCursorBitmap;
typedef struct {
    uint32_t biSize; int32_t biWidth, biHeight; uint16_t biPlanes, biBitCount;
    uint32_t biCompression, biSizeImage; int32_t biXPelsPerMeter, biYPelsPerMeter;
    uint32_t biClrUsed, biClrImportant;
} OBSChromeCursorDibHeader;
int __stdcall GetCursorInfo(OBSChromeCursorInfo *);
int __stdcall GetPhysicalCursorPos(OBSChromeCursorPoint *);
void * __stdcall LoadCursorW(void *, const uint16_t *);
void * __stdcall CopyIcon(void *);
int __stdcall GetIconInfo(void *, OBSChromeCursorIconInfo *);
int __stdcall DestroyIcon(void *);
int __stdcall DrawIconEx(void *, int, int, void *, int, int, unsigned int, void *, unsigned int);
int __stdcall GetObjectW(void *, int, void *);
void * __stdcall CreateCompatibleDC(void *);
int __stdcall DeleteDC(void *);
int __stdcall DeleteObject(void *);
void * __stdcall SelectObject(void *, void *);
void * __stdcall CreateDIBSection(void *, const void *, unsigned int, void **, void *, uint32_t);
int __stdcall GdiFlush(void);
long __stdcall DwmGetWindowAttribute(void *, unsigned long, void *, unsigned long);
void * __cdecl gs_texture_create(uint32_t, uint32_t, int, uint32_t, const uint8_t **, uint32_t);
void __cdecl gs_texture_destroy(void *);
void * __cdecl obs_get_base_effect(int);
void * __cdecl gs_effect_get_param_by_name(const void *, const char *);
void __cdecl gs_effect_set_texture_srgb(void *, void *);
void __cdecl gs_effect_set_float(void *, float);
bool __cdecl gs_effect_loop(void *, const char *);
void __cdecl gs_draw_sprite(void *, uint32_t, uint32_t, uint32_t);
void __cdecl gs_matrix_push(void);
void __cdecl gs_matrix_pop(void);
void __cdecl gs_matrix_translate3f(float, float, float);
void __cdecl gs_blend_state_push(void);
void __cdecl gs_blend_state_pop(void);
void __cdecl gs_enable_blending(bool);
void __cdecl gs_blend_function_separate(int, int, int, int);
bool __cdecl gs_framebuffer_srgb_enabled(void);
void __cdecl gs_enable_framebuffer_srgb(bool);
]]
end
local loaded, user, gdi, dwm, gfx = pcall(function()
    return ffi.load('user32'), ffi.load('gdi32'), ffi.load('dwmapi'), ffi.load('obs')
end)
local unavailable = not loaded and tostring(user) or nil
local function valid(p) return p ~= nil and p ~= ffi.NULL end
-- OBS replaces Lua's global error() with a logging hook that returns normally.
-- assert remains the Lua builtin and must be used for pcall-based unwinding.
local builtin_assert = assert
local function fail(message) builtin_assert(false, message) end
local function check(value, operation) if value == 0 then fail(operation .. ' failed') end end

-- Encode linear premultiplied color into an sRGB texture. The OBS default
-- effect samples it as sRGB and ONE/INVSRCALPHA blends in linear space.
local linear = {}
for i = 0, 255 do
    local v = i / 255
    linear[i] = v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
end
local function encoded(v)
    v = math.max(0, math.min(1, v))
    return math.floor(255 * (v <= 0.0031308 and 12.92 * v or 1.055 * v ^ (1 / 2.4) - 0.055) + 0.5)
end

function M.new()
    if unavailable then return nil, 'Cursor libraries unavailable: ' .. unavailable end
    return {
        ci = ffi.new('OBSChromeCursorInfo'), point = ffi.new('OBSChromeCursorPoint'),
        rect = ffi.new('OBSChromeCursorRect'), ii = ffi.new('OBSChromeCursorIconInfo'),
        bitmap = ffi.new('OBSChromeCursorBitmap'), header = ffi.new('OBSChromeCursorDibHeader'),
        layers = ffi.new('const uint8_t *[1]'),
        default_cursor = user.LoadCursorW(nil, ffi.cast('const uint16_t *', 32512)), -- IDC_ARROW, borrowed
        frames = 0, shape_changes = 0, opaque_pixels = 0,
    }
end

-- Extracts a copy of a system cursor without graphics access or input changes.
-- Draw on black and white backgrounds to recover normal source-over alpha;
-- pixels that invert their background get a second inversion mask texture.
function M.extract(s, cursor)
    if not s or s.destroyed then return nil, 'Cursor state is unavailable' end
    cursor = cursor or s.default_cursor
    if not valid(cursor) then return nil, 'No cursor handle available' end
    local icon, black_dc, white_dc, black_bmp, white_bmp, black_old, white_old
    local image
    local success, reason = pcall(function()
        icon = user.CopyIcon(cursor)
        if not valid(icon) then fail('CopyIcon failed') end
        ffi.fill(s.ii, ffi.sizeof(s.ii), 0)
        check(user.GetIconInfo(icon, s.ii), 'GetIconInfo')
        local dimensions = valid(s.ii.hbmColor) and s.ii.hbmColor or s.ii.hbmMask
        if not valid(dimensions) then fail('Cursor has no bitmap') end
        check(gdi.GetObjectW(dimensions, ffi.sizeof(s.bitmap), s.bitmap), 'GetObjectW')
        local width, height = tonumber(s.bitmap.bmWidth), tonumber(s.bitmap.bmHeight)
        if not valid(s.ii.hbmColor) then height = height / 2 end
        if width < 1 or height < 1 or width > 1024 or height > 1024 or height % 1 ~= 0 then
            fail('Unsupported cursor bitmap dimensions')
        end
        black_dc, white_dc = gdi.CreateCompatibleDC(nil), gdi.CreateCompatibleDC(nil)
        if not valid(black_dc) or not valid(white_dc) then fail('CreateCompatibleDC failed') end
        ffi.fill(s.header, ffi.sizeof(s.header), 0)
        s.header.biSize, s.header.biWidth, s.header.biHeight = ffi.sizeof(s.header), width, -height
        s.header.biPlanes, s.header.biBitCount = 1, 32
        local black_bits, white_bits = ffi.new('void *[1]'), ffi.new('void *[1]')
        black_bmp = gdi.CreateDIBSection(black_dc, s.header, 0, black_bits, nil, 0)
        white_bmp = gdi.CreateDIBSection(white_dc, s.header, 0, white_bits, nil, 0)
        if not valid(black_bmp) or not valid(white_bmp) or not valid(black_bits[0]) or not valid(white_bits[0]) then
            fail('CreateDIBSection failed')
        end
        black_old, white_old = gdi.SelectObject(black_dc, black_bmp), gdi.SelectObject(white_dc, white_bmp)
        if not valid(black_old) or not valid(white_old) or black_old == ffi.cast('void *', -1) or white_old == ffi.cast('void *', -1) then
            fail('SelectObject failed')
        end
        local bytes = width * height * 4
        ffi.fill(black_bits[0], bytes, 0)
        ffi.fill(white_bits[0], bytes, 255)
        check(user.DrawIconEx(black_dc, 0, 0, icon, width, height, 0, nil, 3), 'DrawIconEx black')
        check(user.DrawIconEx(white_dc, 0, 0, icon, width, height, 0, nil, 3), 'DrawIconEx white')
        check(gdi.GdiFlush(), 'GdiFlush')
        local black, white = ffi.cast('uint8_t *', black_bits[0]), ffi.cast('uint8_t *', white_bits[0])
        local pixels, inverse = ffi.new('uint8_t[?]', bytes), ffi.new('uint8_t[?]', bytes)
        local opaque, inverse_count = 0, 0
        for offset = 0, bytes - 4, 4 do
            local delta = ((tonumber(white[offset]) - tonumber(black[offset])) +
                (tonumber(white[offset + 1]) - tonumber(black[offset + 1])) +
                (tonumber(white[offset + 2]) - tonumber(black[offset + 2]))) / 3
            if delta < -1 then
                local a = math.min(255, math.floor(-delta + 0.5))
                local color = encoded(a / 255)
                inverse[offset], inverse[offset + 1], inverse[offset + 2], inverse[offset + 3] = color, color, color, a
                inverse_count, opaque = inverse_count + 1, opaque + 1
            else
                local a = math.max(0, math.min(255, math.floor(255 - delta + 0.5)))
                pixels[offset + 3] = a
                if a > 0 then
                    for channel = 0, 2 do
                        local straight = math.min(255, math.floor(tonumber(black[offset + channel]) * 255 / a + 0.5))
                        pixels[offset + channel] = encoded(linear[straight] * a / 255)
                    end
                    opaque = opaque + 1
                end
            end
        end
        if opaque == 0 then fail('Cursor bitmap is fully transparent') end
        image = {width = width, height = height, hotspot_x = tonumber(s.ii.xHotspot),
            hotspot_y = tonumber(s.ii.yHotspot), pixels = pixels, inverse = inverse,
            opaque_pixels = opaque, inverse_pixels = inverse_count}
    end)
    -- Release every GetIconInfo/CopyIcon/GDI allocation even on partial failure.
    if valid(black_old) and black_old ~= ffi.cast('void *', -1) then gdi.SelectObject(black_dc, black_old) end
    if valid(white_old) and white_old ~= ffi.cast('void *', -1) then gdi.SelectObject(white_dc, white_old) end
    if valid(black_bmp) then gdi.DeleteObject(black_bmp) end
    if valid(white_bmp) then gdi.DeleteObject(white_bmp) end
    if valid(black_dc) then gdi.DeleteDC(black_dc) end
    if valid(white_dc) then gdi.DeleteDC(white_dc) end
    if valid(icon) then
        if valid(s.ii.hbmMask) then gdi.DeleteObject(s.ii.hbmMask) end
        if valid(s.ii.hbmColor) then gdi.DeleteObject(s.ii.hbmColor) end
        user.DestroyIcon(icon)
    end
    -- Prevent stale bitmap handles from a previous successful extraction from
    -- being deleted if a later CopyIcon fails before GetIconInfo.
    ffi.fill(s.ii, ffi.sizeof(s.ii), 0)
    if not success then return nil, tostring(reason) end
    return image
end

local function classic_arrow()
    local width, height = 24, 32
    local pixels, inverse = ffi.new('uint8_t[?]', width * height * 4), ffi.new('uint8_t[?]', width * height * 4)
    local vertices = {{1, 1}, {1, 24}, {7, 18}, {12, 29}, {17, 26}, {12, 16}, {22, 16}}
    local function inside(x, y)
        local hit, previous = false, #vertices
        for i = 1, #vertices do
            local a, b = vertices[i], vertices[previous]
            if (a[2] > y) ~= (b[2] > y) and x < (b[1] - a[1]) * (y - a[2]) / (b[2] - a[2]) + a[1] then
                hit = not hit
            end
            previous = i
        end
        return hit
    end
    local count = 0
    for y = 0, height - 1 do
        for x = 0, width - 1 do
            if inside(x + 0.5, y + 0.5) then
                local offset = (y * width + x) * 4
                local border = not (inside(x - 0.5, y + 0.5) and inside(x + 1.5, y + 0.5) and
                    inside(x + 0.5, y - 0.5) and inside(x + 0.5, y + 1.5))
                local color = border and 255 or 0
                pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3] = color, color, color, 255
                count = count + 1
            end
        end
    end
    return {width = width, height = height, hotspot_x = 1, hotspot_y = 1,
        pixels = pixels, inverse = inverse, opaque_pixels = count, inverse_pixels = 0}
end

local function update_shape(s, cursor)
    if s.fallback_kind and s.fallback_kind ~= 'native' then
        local refreshed_default = user.LoadCursorW(nil, ffi.cast('const uint16_t *', 32512))
        if valid(refreshed_default) then s.default_cursor = refreshed_default end
    end
    local image, reason = M.extract(s, cursor)
    local fallback = 'native'
    if not image then
        if valid(s.default_cursor) and cursor ~= s.default_cursor then
            image = M.extract(s, s.default_cursor)
            fallback = 'system-arrow'
        end
        if not image then image, fallback = classic_arrow(), 'classic-arrow' end
    end
    s.layers[0] = image.pixels
    local texture = gfx.gs_texture_create(image.width, image.height, 5, 1, s.layers, 0) -- GS_BGRA
    if not valid(texture) then fail('Creating cursor texture failed') end
    local inversion
    if image.inverse_pixels > 0 then
        s.layers[0] = image.inverse
        local created, result = pcall(gfx.gs_texture_create, image.width, image.height, 5, 1, s.layers, 0)
        inversion = created and result or nil
        if not valid(inversion) then gfx.gs_texture_destroy(texture); fail('Creating inverse cursor texture failed') end
    end
    if valid(s.texture) then gfx.gs_texture_destroy(s.texture) end
    if valid(s.inversion) then gfx.gs_texture_destroy(s.inversion) end
    s.texture, s.inversion, s.image, s.shape = texture, inversion, image, cursor
    s.shape_changes, s.opaque_pixels = s.shape_changes + 1, image.opaque_pixels
    s.cursor_width, s.cursor_height = image.width, image.height
    s.fallback_kind, s.fallback_reason = fallback, fallback ~= 'native' and reason or nil
    s.retry_frame = s.frames
end

local function draw_graphics(s, x, y, scale_x, scale_y, effect, parameter)
    gfx.gs_blend_state_push(); s.pushed_blend = true
    gfx.gs_enable_blending(true)
    gfx.gs_enable_framebuffer_srgb(true)
    gfx.gs_blend_function_separate(1, 5, 1, 5) -- ONE / INVSRCALPHA, premultiplied
    gfx.gs_matrix_push(); s.pushed_matrix = true
    gfx.gs_matrix_translate3f(x - s.image.hotspot_x * scale_x, y - s.image.hotspot_y * scale_y, 0)
    gfx.gs_effect_set_texture_srgb(parameter, s.texture)
    local draw_width, draw_height = math.max(1, math.floor(s.image.width * scale_x + 0.5)), math.max(1, math.floor(s.image.height * scale_y + 0.5))
    local primary_passes = 0
    while gfx.gs_effect_loop(effect, 'Draw') do
        gfx.gs_draw_sprite(s.texture, 0, draw_width, draw_height)
        primary_passes = primary_passes + 1
    end
    if primary_passes == 0 then fail('Cursor primary effect produced no draw passes') end
    if valid(s.inversion) then
        gfx.gs_blend_function_separate(7, 5, 1, 5) -- INVDSTCOLOR / INVSRCALPHA
        gfx.gs_effect_set_texture_srgb(parameter, s.inversion)
        local inverse_passes = 0
        while gfx.gs_effect_loop(effect, 'Draw') do
            gfx.gs_draw_sprite(s.inversion, 0, draw_width, draw_height)
            inverse_passes = inverse_passes + 1
        end
        if inverse_passes == 0 then fail('Cursor inverse effect produced no draw passes') end
    end
end

local function draw_impl(s, hwnd, width, height)
    if not s or s.destroyed then fail('Cursor state is unavailable') end
    if not width or not height or width < 1 or height < 1 then fail('Invalid cursor output dimensions') end
    local cursor = s.shape or s.default_cursor
    local scale_x, scale_y = 1, 1
    local x, y = s.last_x or math.floor(width / 2), s.last_y or math.floor(height / 2)
    if valid(hwnd) then
        if dwm.DwmGetWindowAttribute(hwnd, 9, s.rect, ffi.sizeof(s.rect)) ~= 0 then
            fail('Reading captured window frame bounds failed')
        end
        local frame_width, frame_height = s.rect.right - s.rect.left, s.rect.bottom - s.rect.top
        if frame_width < 1 or frame_height < 1 then fail('Captured window frame is empty') end
        scale_x, scale_y = width / frame_width, height / frame_height
        s.ci.cbSize = ffi.sizeof(s.ci)
        check(user.GetCursorInfo(s.ci), 'GetCursorInfo')
        check(user.GetPhysicalCursorPos(s.point), 'GetPhysicalCursorPos')
        if bit.band(s.ci.flags, 1) ~= 0 and valid(s.ci.hCursor) and
            s.point.x >= s.rect.left and s.point.x < s.rect.right and
            s.point.y >= s.rect.top and s.point.y < s.rect.bottom then
            x, y = (s.point.x - s.rect.left) * scale_x, (s.point.y - s.rect.top) * scale_y
            cursor = s.ci.hCursor
        end
    end
    x, y = math.max(0, math.min(width - 1, x)), math.max(0, math.min(height - 1, y))
    if not valid(cursor) then fail('No current or default cursor available') end
    local retry_fallback = s.fallback_kind and s.fallback_kind ~= 'native' and s.frames - (s.retry_frame or 0) >= 60
    if not s.image or cursor ~= s.shape or retry_fallback then update_shape(s, cursor) end
    local effect = gfx.obs_get_base_effect(0) -- OBS_EFFECT_DEFAULT
    if not valid(effect) then fail('Default OBS cursor effect unavailable') end
    local parameter = gfx.gs_effect_get_param_by_name(effect, 'image')
    if not valid(parameter) then fail('OBS cursor image parameter unavailable') end
    local multiplier = gfx.gs_effect_get_param_by_name(effect, 'multiplier')
    if valid(multiplier) then gfx.gs_effect_set_float(multiplier, 1.0) end
    s.pushed_blend, s.pushed_matrix = false, false
    local previous_srgb = gfx.gs_framebuffer_srgb_enabled()
    local rendered, failure = pcall(draw_graphics, s, x, y, scale_x, scale_y, effect, parameter)
    if s.pushed_matrix then gfx.gs_matrix_pop() end
    gfx.gs_enable_framebuffer_srgb(previous_srgb)
    if s.pushed_blend then gfx.gs_blend_state_pop() end
    if not rendered then fail(failure) end
    s.last_x, s.last_y, s.frames = x, y, s.frames + 1
    return true
end

function M.draw(s, hwnd, width, height)
    if unavailable then return nil, 'Cursor libraries unavailable: ' .. unavailable end
    local success, result = pcall(draw_impl, s, hwnd, width, height)
    if not success then return nil, tostring(result) end
    return result
end

function M.destroy(s)
    if not s or s.destroyed then return end
    if valid(s.texture) then gfx.gs_texture_destroy(s.texture) end
    if valid(s.inversion) then gfx.gs_texture_destroy(s.inversion) end
    s.texture, s.inversion, s.image, s.shape, s.destroyed = nil, nil, nil, nil, true
end

return M
