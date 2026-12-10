-- LuaJIT tests; no frontend function is called against a headless OBS library.
local ffi = require('ffi')
assert(ffi.os == 'Windows', 'Requires Windows LuaJIT')
local original_load, original_string = ffi.load, ffi.string
local state, blocks = {}, {}
local function fixture(failure)
    state, blocks = {failure = failure, calls = 0, frees = 0}, {}
    local api = {
        obs_frontend_get_last_screenshot = function()
            state.calls = state.calls + 1
            if state.failure == 'call' then error('mock call failed') end
            if state.failure == 'null' then return ffi.NULL end
            local path = state.failure == 'empty' and '' or 'C:/снимки/кадр.png'
            local block = ffi.new('char[?]', #path + 1, path)
            blocks[#blocks + 1] = block
            state.pointer = ffi.cast('char *', block)
            return state.pointer
        end,
    }
    local core = {
        bfree = function(pointer)
            assert(pointer == state.pointer, 'Must free exactly the returned allocation')
            state.frees = state.frees + 1
        end,
    }
    ffi.load = function(name)
        if failure == 'load' then error('mock DLL missing') end
        if name == 'obs-frontend-api' then
            if failure == 'symbol' then return setmetatable({}, {__index = function() error('mock export missing') end}) end
            return api
        end
        assert(name == 'obs', name)
        return core
    end
    local loaded, helper = pcall(dofile, 'scripts/frontend_helpers.lua')
    ffi.load = original_load
    assert(loaded, helper)
    assert(state.calls == 0, 'Module loading must not invoke the frontend')
    return helper
end

local helper = fixture()
assert(helper.get_last_screenshot() == 'C:/снимки/кадр.png')
assert(state.calls == 1 and state.frees == 1)
helper = fixture('empty')
assert(helper.get_last_screenshot() == '' and state.frees == 1)
for _, failure in ipairs({'null', 'call', 'load', 'symbol'}) do
    helper = fixture(failure)
    local path, reason = helper.get_last_screenshot()
    assert(path == nil and type(reason) == 'string', failure)
    assert(state.frees == 0, failure .. ' must not free a nonexistent allocation')
end
helper = fixture()
ffi.string = function() error('mock string copy failed') end
local path, reason = helper.get_last_screenshot()
ffi.string = original_string
assert(path == nil and reason:find('Copying screenshot path', 1, true))
assert(state.frees == 1, 'Copy failure must still free the allocation')
print('PASS frontend helper mock: UTF-8/empty/null, ownership, copy/call/load/export failures, reload')

-- Redirect DLL names only for a headless runner: normal OBS resolves them from
-- its own executable directory. Bind exports without calling frontend code.
local binary = os.getenv('OBS_CHROME_HOLD_TEST_OBS_BIN') or
    'C:/Program Files (x86)/Steam/steamapps/common/OBS Studio/bin/64bit/'
if binary:sub(-1) ~= '/' and binary:sub(-1) ~= '\\' then binary = binary .. '/' end
ffi.cdef[[
int __stdcall MultiByteToWideChar(unsigned int, uint32_t, const char *, int, uint16_t *, int);
void * __stdcall LoadLibraryExW(const uint16_t *, void *, uint32_t);
int __stdcall FreeLibrary(void *);
uint32_t __stdcall GetLastError(void);
]]
local kernel = original_load('kernel32')
local library_path = (binary .. 'obs-frontend-api.dll'):gsub('/', '\\')
local count = kernel.MultiByteToWideChar(65001, 8, library_path, #library_path, nil, 0)
assert(count > 0)
local wide = ffi.new('uint16_t[?]', count + 1)
assert(kernel.MultiByteToWideChar(65001, 8, library_path, #library_path, wide, count) == count)
-- Resolve dependencies beside the OBS DLL without changing PATH/search settings.
local native_handle = kernel.LoadLibraryExW(wide, nil, 8)
assert(native_handle ~= nil, 'Cannot load OBS frontend DLL/dependencies: ' .. tonumber(kernel.GetLastError()))
local real_loads = 0
ffi.load = function(name)
    real_loads = real_loads + 1
    local library = original_load(binary .. name .. '.dll')
    -- Permit symbol lookup only, with a sentinel if production code accidentally
    -- invokes the frontend function while loading.
    if name == 'obs-frontend-api' then
        assert(library.obs_frontend_get_last_screenshot)
        return {obs_frontend_get_last_screenshot = function() error('Headless frontend invocation forbidden') end}
    end
    assert(library.bfree)
    return library
end
local loaded, real_helper = pcall(dofile, 'scripts/frontend_helpers.lua')
ffi.load = original_load
kernel.FreeLibrary(native_handle)
assert(loaded, real_helper)
assert(real_loads == 2, 'Expected both real DLL bindings')
assert(type(real_helper.get_last_screenshot) == 'function')
print('PASS real frontend/core DLL export binding; no headless frontend call')
