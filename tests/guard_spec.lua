-- Real Windows ABI regression: too-large GetClassNameW buffers return zero.
-- Uses the existing desktop HWND, does not create/focus/change any window.
local ffi = require('ffi')
ffi.cdef[[void * __stdcall GetDesktopWindow(void);]]
local original = ffi.load
local user = original('user32')
local checked = false
ffi.load = function(name)
    local dll = original(name)
    if name ~= 'user32' then return dll end
    return setmetatable({
        GetForegroundWindow = function() return user.GetDesktopWindow() end,
        GetClassNameW = function(hwnd, buffer, length)
            local n = dll.GetClassNameW(hwnd, buffer, length)
            assert(n > 0, 'Native GetClassNameW rejected the buffer size')
            checked = true
            return n
        end
    }, {__index = dll})
end
package.path = './scripts/?.lua;' .. package.path
local guard = require('win_guard')
assert(guard.foreground() == nil, 'Desktop must never arm Chrome capture')
assert(not guard.unique_title('Chrome Hold missing window 94ef2c19'), 'Nonexistent title must be rejected')
guard.close()
ffi.load = original
assert(checked, 'Native class-name API was not exercised')
print('PASS native guard: Win32 class-name buffer accepted; desktop rejected')

local window_count, own_window, title_reads = 2, false, 0
ffi.load = function(name)
    local dll = original(name)
    if name ~= 'user32' then return dll end
    return setmetatable({
        EnumWindows = function(callback)
            for i = 1, window_count do
                if callback(ffi.cast('void *', i), 0) == 0 then return 0 end
            end
            return 1
        end,
        IsWindowVisible = function() return 1 end,
        GetWindowThreadProcessId = function(_, pid)
            pid[0] = own_window and original('kernel32').GetCurrentProcessId() or 4294967294
            return 1
        end,
        GetWindowTextW = function(_, buffer)
            title_reads = title_reads + 1
            for i = 1, 3 do buffer[i - 1] = ('DUP'):byte(i) end
            buffer[3] = 0
            return 3
        end
    }, {__index = dll})
end
local duplicate_guard = dofile('scripts/win_guard.lua')
assert(not duplicate_guard.unique_title('DUP'), 'Duplicate titles must be rejected')
window_count = 1
assert(duplicate_guard.unique_title('DUP'), 'One matching window must be accepted')
window_count = 0
assert(not duplicate_guard.unique_title('DUP'), 'Missing title must be rejected')
window_count, own_window = 1, true
local before_reads = title_reads
assert(not duplicate_guard.unique_title('DUP'), 'Own-process UI windows must be excluded')
assert(title_reads == before_reads, 'Never send WM_GETTEXT to OBS UI from the graphics thread')
duplicate_guard.close(); ffi.load = original
print('PASS guard title enumeration: duplicate/unique/missing titles, own-process deadlock exclusion, callback cleanup')
