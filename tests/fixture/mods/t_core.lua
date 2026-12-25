-- Основные проверки API. Результаты уходят в C++ через native-вызов t_report.
local R = native.fn(module.proc("test", "t_report"), "cdecl", "si>v")
local function check(name, cond) R(name, cond and 1 or 0) end

-- native: cdecl / float / double / строки / указатели / thiscall / ошибки
local add3 = native.fn(module.proc("test", "t_add3"), "cdecl", "iii>i")
check("native.cdecl_int", add3(1, 2, 3) == 321)
local fmul = native.fn(module.proc("test", "t_fmul"), "cdecl", "ff>f")
check("native.float", fmul(1.5, 4) == 6.0)
local dmix = native.fn(module.proc("test", "t_dmix"), "cdecl", "did>d")
check("native.double", dmix(2.5, 4, 0.25) == 10.25)
local slen = native.fn(module.proc("test", "t_strlen"), "cdecl", "s>i")
check("native.string", slen("hello") == 5 and slen(nil) == -1)
check("native.cdecl_shortcut", native.cdecl(module.proc("test", "t_add3"), "iii>i", 0, 1, 0) == 10)
local q = native.fn(module.proc("test", "t_q"), "cdecl", "qi>q")
check("native.int64", q(5000000000, 9) == 15000000009)
local isbig = native.fn(module.proc("test", "t_isbig"), "cdecl", "i>b")
check("native.bool_ret", isbig(100) == true and isbig(1) == false)
local retp = native.fn(module.proc("test", "t_retptr"), "cdecl", "i>p")
check("native.ptr_ret_nil", retp(0) == nil and retp(5) == 5)
check("native.err_argcount", select(1, pcall(add3, 1, 2)) == false)
check("native.err_badsig", select(1, pcall(native.fn, module.proc("test", "t_add3"), "cdecl", "iz>i")) == false)
check("native.err_nilfn", select(1, pcall(native.call, 0, "cdecl", "i>i", 1)) == false)
check("native.err_badtype", select(1, pcall(add3, 1, {}, 3)) == false)

-- mem
local buf = mem.alloc(64)
mem.write(buf, "u32", 0xDEADBEEF)
check("mem.u32", mem.read(buf, "u32") == 0xDEADBEEF)
mem.write(buf + 4, "f32", 1.5, 2.5, 3.5)
local fl = mem.read(buf + 4, "f32", 3)
check("mem.f32_array", fl[1] == 1.5 and fl[2] == 2.5 and fl[3] == 3.5)
mem.write(buf + 16, "i16", -2)
check("mem.i16_neg", mem.read(buf + 16, "i16") == -2 and mem.read(buf + 16, "u16") == 0xFFFE)
mem.write_string(buf + 20, "bp-lua")
check("mem.string", mem.read_string(buf + 20) == "bp-lua" and mem.bytes(buf + 20, 2) == "bp")
mem.patch(buf + 32, "\x11\x22\x33\x44")
check("mem.scan", mem.scan(buf, 64, "11 22 ?? 44") == buf + 32 and mem.scan(buf, 64, "11 22 99 44") == nil)
check("mem.scan_all", #mem.scan(buf, 64, "?? 22", true) >= 1)
mem.fill(buf + 40, 4, 0xAB)
check("mem.fill", mem.read(buf + 40, "u32") == 0xABABABAB)
mem.copy(buf + 48, buf + 40, 4)
check("mem.copy", mem.read(buf + 48, "u32") == 0xABABABAB)
local okr, er = pcall(mem.read, 8, "u32")
check("mem.bad_read_errors", okr == false and tostring(er):find("недоступен") ~= nil)
local okt = pcall(mem.read, buf, "nope")
check("mem.bad_type_errors", okt == false)
check("mem.ptr_null_nil", mem.read(buf + 56, "ptr") == nil)
local fill = native.fn(module.proc("test", "t_fill"), "cdecl", "pi>")
fill(buf, 4)
local ints = mem.read(buf, "i32", 4)
check("native.out_buffer", ints[1] == 1 and ints[4] == 4)
local obj = mem.alloc(8); mem.write(obj, "i32", 7)
local tthis = native.fn(module.proc("test", "t_this"), "thiscall", "pii>i")
check("native.thiscall", tthis(obj, 3, 4) == 7034)
mem.free(buf); mem.free(obj)
check("mem.double_free_errors", select(1, pcall(mem.free, buf)) == false)

-- module / player / окружение
check("module.base_missing", module.base("no_such.dll") == nil)
check("module.proc_found", type(module.proc("test", "t_add3")) == "number")
check("player.ptr_nil", player.ptr() == nil)
check("env.MOD", MOD.name == "t_core" and type(MOD.dir) == "string")
t_core_private = 1
check("env.isolated_globals", rawget(_G, "t_core_private") == nil)
check("lib.package_cpath_disabled", package.cpath == "" and package.loadlib == nil)
check("lib.os_execute_removed", os.execute == nil and io.popen == nil)

-- события и консоль
local frames = 0
events.on("frame", function(dt)
    frames = frames + 1
    if frames == 3 then check("event.frame_x3", true) end
    if input.pressed(input.VK.A) then check("input.pressed", true) end
    if input.released(input.VK.A) then check("input.released", true) end
    check("event.frame_dt_number", type(dt) == "number")
end)
events.on("init", function() check("event.init", true) end)
events.on("launch", function() check("event.launch", true) end)
events.on("shutdown", function() check("event.shutdown", true) end)

console.register("testcmd", function(args, argv)
    check("console.args", args == 'a b "c d"' and #argv == 3 and argv[3] == "c d")
end, "тестовая команда")
console.register("declined", function() return false end)
console.register("boom", function() error("console boom") end)
check("console.bad_name", select(1, pcall(console.register, "a b", function() end)) == false)
console.print("hello console")
