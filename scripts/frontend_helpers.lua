-- FFI replacements for frontend calls whose Lua SWIG binding loses ownership.
-- No fallback to obs_frontend_get_last_screenshot's leaking Lua binding.
local M = {}
local ok, ffi = pcall(require, 'ffi')
if not ok or ffi.os ~= 'Windows' then
    function M.get_last_screenshot() return nil, 'Frontend helper requires Windows LuaJIT FFI' end
    return M
end

if not pcall(ffi.typeof, 'OBSChromeHoldScreenshotGetter') then
    ffi.cdef[[
    typedef char * (__cdecl *OBSChromeHoldScreenshotGetter)(void);
    char * __cdecl obs_frontend_get_last_screenshot(void);
    void __cdecl bfree(void *);
    ]]
end

local loaded, frontend, libobs, get_path, free = pcall(function()
    local api, core = ffi.load('obs-frontend-api'), ffi.load('obs')
    -- Resolve now: ffi.load success alone does not ensure the exports exist.
    return api, core, api.obs_frontend_get_last_screenshot, core.bfree
end)
if not loaded then
    local reason = 'Frontend helper unavailable: ' .. tostring(frontend)
    function M.get_last_screenshot() return nil, reason end
    return M
end

function M.get_last_screenshot()
    -- Keep library references in the closure while their function pointers are
    -- in use. In OBS these modules are already loaded by the application.
    local keep_frontend, keep_libobs = frontend, libobs
    local called, pointer = pcall(get_path)
    if not called then return nil, 'Reading screenshot path failed: ' .. tostring(pointer) end
    if pointer == nil or pointer == ffi.NULL then return nil, 'No screenshot path available' end
    local copied, path = pcall(ffi.string, pointer)
    local freed, failure = pcall(free, pointer)
    if not freed then return nil, 'Freeing screenshot path failed: ' .. tostring(failure) end
    if not copied then return nil, 'Copying screenshot path failed: ' .. tostring(path) end
    return path
end

return M
