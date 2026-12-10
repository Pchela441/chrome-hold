-- Run with LuaJIT from the project directory. Replaces only DLL bindings;
-- does not read or write the Windows clipboard or access image files.
local ffi = require("ffi")
assert(ffi.os == "Windows", "These mock tests require Windows LuaJIT")
local state, allocations = {}, {}
local function hit(name) state[name] = (state[name] or 0) + 1 end
local function handle(n) return ffi.cast("void *", n) end
local libraries = {
    kernel32 = {
        GetLastError = function() return 5 end,
        MultiByteToWideChar = function(_, _, text, length, out, capacity)
            hit("convert")
            if out ~= nil then
                for i = 0, length - 1 do out[i] = text:byte(i + 1) end
            end
            return length
        end,
        GlobalAlloc = function(_, size)
            hit("allocate")
            if state.fail == "allocate" then return nil end
            local block = ffi.new("uint8_t[?]", size)
            allocations[#allocations + 1] = block
            return ffi.cast("void *", block)
        end,
        GlobalLock = function(memory) hit("lock"); return memory end,
        GlobalUnlock = function() hit("unlock"); return 0 end,
        GlobalFree = function() hit("free"); return nil end,
    },
    user32 = {
        GetDesktopWindow = function() return handle(100) end,
        OpenClipboard = function(owner)
            hit("open")
            assert(owner == handle(100), "Clipboard owner must be nonnull")
            return state.fail == "busy" and 0 or 1
        end,
        EmptyClipboard = function() hit("empty"); return 1 end,
        SetClipboardData = function(format, memory)
            hit("set")
            assert(format == 8, "Expected CF_DIB")
            local header = ffi.cast("OBSClipboardBitmapInfoHeader *", memory)
            assert(header.biSize == 40 and header.biWidth == 2 and header.biHeight == 2)
            assert(header.biBitCount == 32 and header.biPlanes == 1 and header.biSizeImage == 16)
            if state.fail == "set" then return nil end
            return memory
        end,
        CloseClipboard = function() hit("close"); return 1 end,
    },
    gdi32 = {
        CreateCompatibleDC = function() hit("dc"); return handle(200) end,
        DeleteDC = function() hit("delete_dc"); return 1 end,
        DeleteObject = function() hit("delete_bitmap"); return 1 end,
        GetDIBits = function(_, _, _, height, pixels)
            hit("dib")
            ffi.fill(pixels, 16, 255)
            return state.fail == "dib" and 0 or height
        end,
    },
    gdiplus = {
        GdiplusStartup = function(token, startup)
            hit("startup"); assert(startup.GdiplusVersion == 1); token[0] = 123; return 0
        end,
        GdiplusShutdown = function(token) hit("shutdown"); assert(token == 123) end,
        GdipCreateBitmapFromFile = function(path, image)
            hit("load"); assert(path[0] ~= 0); image[0] = handle(300)
            return state.fail == "load" and 2 or 0
        end,
        GdipGetImageWidth = function(_, width) width[0] = 2; return 0 end,
        GdipGetImageHeight = function(_, height) height[0] = 2; return 0 end,
        GdipCreateHBITMAPFromBitmap = function(_, bitmap) hit("bitmap"); bitmap[0] = handle(400); return 0 end,
        GdipDisposeImage = function() hit("dispose"); return 0 end,
    },
}
local original_load = ffi.load
ffi.load = function(name) assert(libraries[name], name); return libraries[name] end
local loaded, clipboard = pcall(dofile, "scripts/clipboard.lua")
ffi.load = original_load
assert(loaded, clipboard)

local function run(fail)
    state, allocations = {fail = fail}, {}
    return clipboard.set_png("C:/test/image.png")
end
assert(run())
assert(state.set == 1 and state.close == 1 and not state.free, "Ownership must transfer")
assert(state.delete_dc == 1 and state.delete_bitmap == 1 and state.dispose == 1 and state.shutdown == 1)
local saved_error = error
error = function() end -- OBS's global error() logs instead of throwing.
for _, fail in ipairs({"busy", "set", "dib", "allocate", "load"}) do
    local result, reason = run(fail)
    assert(result == nil and type(reason) == "string", fail .. " must return an error")
    assert(state.shutdown == 1 and state.dispose == 1, fail .. " GDI+ cleanup")
    if fail == "busy" then
        assert(not state.empty and not state.close and state.free == 1)
    elseif fail == "set" then
        assert(state.close == 1 and state.free == 1)
    elseif fail == "dib" then
        assert(not state.open and state.free == 1 and state.unlock == 1)
    end
end
error = saved_error
state = {}
assert(clipboard.set_png("") == nil)
assert(clipboard.set_png("bad\0path") == nil)
assert(clipboard.set_png(nil) == nil)
assert(not state.startup and not state.open)
print("PASS clipboard mock: success, ownership, cleanup, busy/error paths, invalid paths; no real clipboard access")

-- Check reload-safe declarations and actual DLL exports/UTF-8 conversion with
-- a deliberately absent image. Failure occurs before OpenClipboard.
local real_clipboard = dofile("scripts/clipboard.lua")
local result, reason = real_clipboard.set_png("C:/__obs_clipboard_test_nonexistent_9841__/отсутствует.png")
assert(result == nil and reason:find("Loading PNG failed %(GDI%+"), tostring(reason))
print("PASS real DLL binding, reload, Unicode missing-path failure; clipboard untouched")
