-- Windows-only PNG -> CF_DIB clipboard helper. No UI or subprocesses.
-- set_png(path) returns true, or nil and an error. A busy clipboard is not
-- retried here: callers may retry later without blocking OBS's render thread.
local M = {}
-- OBS replaces global error() with a log-only function. assert still throws.
local function raise(message) assert(false, message) end
local ok, ffi = pcall(require, "ffi")
if not ok or ffi.os ~= "Windows" then
    function M.set_png() return nil, "Clipboard requires Windows LuaJIT FFI" end
    return M
end

-- LuaJIT keeps FFI declarations across script reloads in the same VM.
if not pcall(ffi.typeof, "OBSClipboardStartupInput") then
ffi.cdef[[
typedef struct {
    uint32_t GdiplusVersion;
    void *DebugEventCallback;
    int SuppressBackgroundThread;
    int SuppressExternalCodecs;
} OBSClipboardStartupInput;
typedef struct {
    uint32_t biSize;
    int32_t biWidth;
    int32_t biHeight;
    uint16_t biPlanes;
    uint16_t biBitCount;
    uint32_t biCompression;
    uint32_t biSizeImage;
    int32_t biXPelsPerMeter;
    int32_t biYPelsPerMeter;
    uint32_t biClrUsed;
    uint32_t biClrImportant;
} OBSClipboardBitmapInfoHeader;
int __stdcall MultiByteToWideChar(unsigned int, uint32_t, const char *, int, uint16_t *, int);
void * __stdcall GlobalAlloc(unsigned int, size_t);
void * __stdcall GlobalLock(void *);
int __stdcall GlobalUnlock(void *);
void * __stdcall GlobalFree(void *);
uint32_t __stdcall GetLastError(void);
void * __stdcall GetDesktopWindow(void);
int __stdcall OpenClipboard(void *);
int __stdcall EmptyClipboard(void);
void * __stdcall SetClipboardData(unsigned int, void *);
int __stdcall CloseClipboard(void);
void * __stdcall CreateCompatibleDC(void *);
int __stdcall DeleteDC(void *);
int __stdcall DeleteObject(void *);
int __stdcall GetDIBits(void *, void *, unsigned int, unsigned int, void *, void *, unsigned int);
int __stdcall GdiplusStartup(uintptr_t *, const OBSClipboardStartupInput *, void *);
void __stdcall GdiplusShutdown(uintptr_t);
int __stdcall GdipCreateBitmapFromFile(const uint16_t *, void **);
int __stdcall GdipGetImageWidth(void *, unsigned int *);
int __stdcall GdipGetImageHeight(void *, unsigned int *);
int __stdcall GdipCreateHBITMAPFromBitmap(void *, void **, uint32_t);
int __stdcall GdipDisposeImage(void *);
]]
end

local loaded, kernel, user, gdi, gdiplus = pcall(function()
    return ffi.load("kernel32"), ffi.load("user32"), ffi.load("gdi32"), ffi.load("gdiplus")
end)
if not loaded then
    function M.set_png() return nil, "Windows clipboard libraries unavailable: " .. tostring(kernel) end
    return M
end

local function nonnull(p) return p ~= nil and p ~= ffi.NULL end

function M.set_png(path)
    if type(path) ~= "string" or path == "" or path:find("\0", 1, true) then
        return nil, "PNG path must be a nonempty UTF-8 string without NUL"
    end
    local token = ffi.new("uintptr_t[1]")
    local started, image, bitmap, dc, memory, locked, opened = false
    local transferred = false
    local function win_error(operation)
        raise(operation .. " failed (Win32 " .. tonumber(kernel.GetLastError()) .. ")")
    end
    local function gdip_error(operation, status)
        if status ~= 0 then raise(operation .. " failed (GDI+ " .. tonumber(status) .. ")") end
    end
    -- Always release resources, including after an FFI/Lua exception. Clipboard
    -- owns memory only after SetClipboardData succeeds; never free it then.
    local success, failure = pcall(function()
        local count = kernel.MultiByteToWideChar(65001, 8, path, #path, nil, 0)
        if count == 0 then win_error("UTF-8 path conversion") end
        local wide = ffi.new("uint16_t[?]", count + 1)
        if kernel.MultiByteToWideChar(65001, 8, path, #path, wide, count) ~= count then
            win_error("UTF-8 path conversion")
        end
        local startup = ffi.new("OBSClipboardStartupInput")
        startup.GdiplusVersion = 1
        gdip_error("GdiplusStartup", gdiplus.GdiplusStartup(token, startup, nil))
        started = true
        local out_image = ffi.new("void *[1]")
        local status = gdiplus.GdipCreateBitmapFromFile(wide, out_image)
        image = out_image[0]
        gdip_error("Loading PNG", status)
        if not nonnull(image) then raise("Loading PNG returned a null image") end
        local width, height = ffi.new("unsigned int[1]"), ffi.new("unsigned int[1]")
        gdip_error("Reading PNG width", gdiplus.GdipGetImageWidth(image, width))
        gdip_error("Reading PNG height", gdiplus.GdipGetImageHeight(image, height))
        local w, h = tonumber(width[0]), tonumber(height[0])
        -- Bound allocation to 512 MiB and valid signed BITMAPINFO dimensions.
        local bytes = w * h * 4
        if w < 1 or h < 1 or w > 2147483647 or h > 2147483647 or bytes > 536870912 then
            raise("PNG dimensions exceed clipboard allocation limit")
        end
        local out_bitmap = ffi.new("void *[1]")
        -- CF_DIB BI_RGB does not provide portable alpha semantics. Flatten any
        -- transparency onto white; OBS source screenshots are opaque SDR RGB.
        status = gdiplus.GdipCreateHBITMAPFromBitmap(image, out_bitmap, 0xffffffff)
        bitmap = out_bitmap[0]
        gdip_error("Creating clipboard bitmap", status)
        if not nonnull(bitmap) then raise("Creating clipboard bitmap returned null") end
        dc = gdi.CreateCompatibleDC(nil)
        if not nonnull(dc) then win_error("CreateCompatibleDC") end
        local header_size = ffi.sizeof("OBSClipboardBitmapInfoHeader")
        memory = kernel.GlobalAlloc(2, header_size + bytes) -- GMEM_MOVEABLE
        if not nonnull(memory) then win_error("GlobalAlloc") end
        locked = kernel.GlobalLock(memory)
        if not nonnull(locked) then win_error("GlobalLock") end
        ffi.fill(locked, header_size + bytes, 0)
        local header = ffi.cast("OBSClipboardBitmapInfoHeader *", locked)
        header.biSize = header_size
        header.biWidth, header.biHeight = w, h -- bottom-up DIB
        header.biPlanes, header.biBitCount = 1, 32
        header.biCompression, header.biSizeImage = 0, bytes -- BI_RGB
        local pixels = ffi.cast("uint8_t *", locked) + header_size
        if gdi.GetDIBits(dc, bitmap, 0, h, pixels, header, 0) ~= h then
            win_error("GetDIBits")
        end
        kernel.GlobalUnlock(memory)
        locked = nil
        local owner = user.GetDesktopWindow()
        if not nonnull(owner) then raise("No desktop clipboard owner available") end
        if user.OpenClipboard(owner) == 0 then win_error("OpenClipboard (busy)") end
        opened = true
        if user.EmptyClipboard() == 0 then win_error("EmptyClipboard") end
        if not nonnull(user.SetClipboardData(8, memory)) then win_error("SetClipboardData") end -- CF_DIB
        transferred = true
    end)
    if opened then user.CloseClipboard() end
    if nonnull(locked) and nonnull(memory) then kernel.GlobalUnlock(memory) end
    if nonnull(memory) and not transferred then kernel.GlobalFree(memory) end
    if nonnull(dc) then gdi.DeleteDC(dc) end
    if nonnull(bitmap) then gdi.DeleteObject(bitmap) end
    if nonnull(image) then gdiplus.GdipDisposeImage(image) end
    if started then gdiplus.GdiplusShutdown(token[0]) end
    if not success then return nil, tostring(failure) end
    return true
end

return M
