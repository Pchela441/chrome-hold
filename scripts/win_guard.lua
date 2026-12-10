-- Windows-only foreground guard. No input injection or focus changes.
local ffi = require('ffi')
ffi.cdef[[
void * __stdcall GetForegroundWindow(void);
int __stdcall IsWindow(void *);
int __stdcall IsIconic(void *);
int __stdcall IsWindowVisible(void *);
int __stdcall EnumWindows(int (__stdcall *)(void *, intptr_t), intptr_t);
int __stdcall GetWindowTextW(void *, uint16_t *, int);
int __stdcall GetClassNameW(void *, uint16_t *, int);
unsigned long __stdcall GetWindowThreadProcessId(void *, unsigned long *);
int __stdcall WideCharToMultiByte(unsigned int, unsigned long, const uint16_t *, int, char *, int, const char *, int *);
void * __stdcall OpenProcess(unsigned long, int, unsigned long);
int __stdcall QueryFullProcessImageNameW(void *, unsigned long, uint16_t *, unsigned long *);
int __stdcall CloseHandle(void *);
unsigned long __stdcall GetCurrentProcessId(void);
]]
local user, kernel = ffi.load('user32'), ffi.load('kernel32')
local M = {}
local function utf8(buf, n)
    local bytes = kernel.WideCharToMultiByte(65001, 0, buf, n, nil, 0, nil, nil)
    if bytes == 0 then return '' end
    local out = ffi.new('char[?]', bytes)
    kernel.WideCharToMultiByte(65001, 0, buf, n, out, bytes, nil, nil)
    return ffi.string(out, bytes)
end
local search_title, matches = nil, 0
local enum_buffer = ffi.new('uint16_t[32768]')
local own_pid = tonumber(kernel.GetCurrentProcessId())
local enum_pid = ffi.new('unsigned long[1]')
local function count_title(hwnd)
    if user.IsWindowVisible(hwnd) ~= 0 then
        -- GetWindowTextW sends WM_GETTEXT synchronously for same-process
        -- windows. OBS's UI may be waiting for this graphics callback: never
        -- read our own UI titles here (screenshot/render deadlock).
        user.GetWindowThreadProcessId(hwnd, enum_pid)
        if tonumber(enum_pid[0]) == own_pid then return 1 end
        local n = user.GetWindowTextW(hwnd, enum_buffer, 32767)
        if n > 0 and utf8(enum_buffer, n) == search_title then matches = matches + 1 end
    end
    return matches < 2 and 1 or 0
end
require('jit').off(count_title, true)
local enum_callback = ffi.cast('int (__stdcall *)(void *, intptr_t)', count_title)
function M.unique_title(title)
    if not enum_callback or title == '' then return false end
    search_title, matches = title, 0
    local completed = user.EnumWindows(enum_callback, 0)
    return completed ~= 0 and matches == 1
end
require('jit').off(M.unique_title, true)
function M.close()
    if enum_callback then enum_callback:free(); enum_callback = nil end
end
function M.foreground()
    local hwnd = user.GetForegroundWindow()
    if hwnd == nil or user.IsWindow(hwnd) == 0 or user.IsIconic(hwnd) ~= 0 then return nil end
    local buf = ffi.new('uint16_t[32768]')
    -- GetClassNameW uses a bounded class-name buffer (Win32 class max 256).
    -- 32768 is rejected by Windows; it made every valid Chrome look unsafe.
    local n = user.GetClassNameW(hwnd, buf, 256)
    if utf8(buf, n) ~= 'Chrome_WidgetWin_1' then return nil end
    local pid = ffi.new('unsigned long[1]')
    user.GetWindowThreadProcessId(hwnd, pid)
    local process = kernel.OpenProcess(0x1000, 0, pid[0])
    if process == nil then return nil end
    local len = ffi.new('unsigned long[1]', 32768)
    local ok = kernel.QueryFullProcessImageNameW(process, 0, buf, len)
    kernel.CloseHandle(process)
    if ok == 0 then return nil end
    local path = utf8(buf, len[0]):lower()
    if not path:match('[/\\]chrome%.exe$') then return nil end
    n = user.GetWindowTextW(hwnd, buf, 32767)
    local title = utf8(buf, n)
    -- Additional guardrail; supported workflow still uses a separate GPT window.
    if title:lower():find('chatgpt', 1, true) then return nil end
    if not M.unique_title(title) then return nil end
    return {key = tostring(hwnd) .. ':' .. tonumber(pid[0]), title = title, hwnd = hwnd}
end
return M
