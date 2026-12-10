-- Read-only native cursor diagnostic; no app/window/input changes.
local ffi = require('ffi')
ffi.cdef[[
typedef struct {long x; long y;} HoldProbePoint;
typedef struct {unsigned long cbSize; unsigned long flags; void *hCursor; HoldProbePoint ptScreenPos;} HoldProbeCursorInfo;
int __stdcall GetCursorInfo(HoldProbeCursorInfo *);
void * __stdcall GetForegroundWindow(void);
typedef struct {long left; long top; long right; long bottom;} HoldProbeRect;
int __stdcall GetWindowRect(void *, HoldProbeRect *);
]]
local ci = ffi.new('HoldProbeCursorInfo'); ci.cbSize = ffi.sizeof(ci)
assert(ffi.load('user32').GetCursorInfo(ci) ~= 0, 'GetCursorInfo failed')
print('Native cursor flags=' .. tonumber(ci.flags) .. '; handle=' .. tostring(ci.hCursor))
local rect = ffi.new('HoldProbeRect')
if ffi.load('user32').GetWindowRect(ffi.load('user32').GetForegroundWindow(), rect) ~= 0 then
    print('Cursor relative to foreground: ' .. tonumber(ci.ptScreenPos.x - rect.left) .. ',' .. tonumber(ci.ptScreenPos.y - rect.top))
    print('Foreground dimensions: ' .. tonumber(rect.right - rect.left) .. 'x' .. tonumber(rect.bottom - rect.top))
end
