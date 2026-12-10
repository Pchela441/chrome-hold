-- Integration test: intentionally replaces the real Windows clipboard with
-- clipboard-fixture.png. Does not read or preserve previous clipboard contents.
-- Run from project root: ./tools/Invoke-Lua.ps1 -Script ./tests/native_clipboard_spec.lua
package.path = 'scripts/?.lua;' .. package.path
local ffi = require('ffi')
assert(ffi.os == 'Windows', 'This integration test requires Windows')
local clipboard = require('clipboard')
ffi.cdef[[
void * __stdcall GetClipboardData(unsigned int);
size_t __stdcall GlobalSize(void *);
]]
local user, kernel = ffi.load('user32'), ffi.load('kernel32')
local function eq(actual, expected, message)
    assert(actual == expected, message .. ': expected ' .. tostring(expected) ..
        ', got ' .. tostring(actual))
end

local ok, failure = clipboard.set_png('tests/clipboard-fixture.png')
assert(ok, 'set_png failed: ' .. tostring(failure))
assert(user.OpenClipboard(nil) ~= 0, 'Cannot open test clipboard for inspection')
local handle, address
local passed, err = pcall(function()
    handle = user.GetClipboardData(8) -- CF_DIB, not CF_BITMAP/CF_DIBV5.
    assert(handle ~= nil, 'CF_DIB is absent after successful set_png')
    local bytes = tonumber(kernel.GlobalSize(handle))
    assert(bytes >= 56, 'CF_DIB allocation is too short for the fixture')
    address = kernel.GlobalLock(handle)
    assert(address ~= nil, 'Cannot lock CF_DIB test memory')
    local header = ffi.cast('OBSClipboardBitmapInfoHeader *', address)
    eq(tonumber(header.biSize), 40, 'BITMAPINFOHEADER size')
    eq(tonumber(header.biWidth), 2, 'width')
    eq(tonumber(header.biHeight), 2, 'positive height means bottom-up rows')
    eq(tonumber(header.biPlanes), 1, 'planes')
    eq(tonumber(header.biBitCount), 32, 'bits per pixel')
    eq(tonumber(header.biCompression), 0, 'BI_RGB compression')
    eq(tonumber(header.biSizeImage), 16, 'pixel allocation size')
    local pixels = ffi.cast('uint8_t *', address) + tonumber(header.biSize)
    local stride = 8 -- ((2 * 32 + 31) / 32 rounded down) * 4.
    local function pixel(x, y, red, green, blue)
        local offset = (1 - y) * stride + x * 4
        eq(tonumber(pixels[offset]), blue, 'blue at ' .. x .. ',' .. y)
        eq(tonumber(pixels[offset + 1]), green, 'green at ' .. x .. ',' .. y)
        eq(tonumber(pixels[offset + 2]), red, 'red at ' .. x .. ',' .. y)
        -- BI_RGB does not define portable alpha; the helper intentionally
        -- flattens transparency before creating this opaque clipboard image.
    end
    pixel(0, 0, 255, 0, 0)     -- top-left red
    pixel(1, 0, 0, 255, 0)     -- top-right green
    pixel(0, 1, 0, 0, 255)     -- bottom-left blue
    pixel(1, 1, 255, 255, 0)   -- bottom-right yellow
end)
if address ~= nil then kernel.GlobalUnlock(handle) end
user.CloseClipboard()
assert(passed, err)
print('PASS native clipboard: real PNG -> CF_DIB, 2x2 dimensions, RGB pixels and bottom-up orientation')
