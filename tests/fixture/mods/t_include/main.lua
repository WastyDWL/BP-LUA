local R = native.fn(module.proc("test", "t_report"), "cdecl", "si>v")
local v = MOD.include("helper.lua")
R("mod.include", v == 123 and helper_loaded == true and 1 or 0)
