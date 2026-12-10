package.path = './scripts/?.lua;' .. package.path
local guard = require('win_guard')
local a = guard.foreground()
print(a and 'Foreground Chrome detected' or 'Foreground is not detectable Chrome')
if a then print(a.title == 'Chrome Hold Test - Google Chrome' and 'Test title matches' or 'Test title differs') end
