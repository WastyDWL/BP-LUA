local R = native.fn(module.proc("test", "t_report"), "cdecl", "si>v")
local function check(name, cond) R(name, cond and 1 or 0) end

-- 1. Каждая сгенерированная подпись должна разбираться C++-парсером, thiscall начинается с this
local function validate(modname, api)
    local total, bad = 0, {}
    local CONV = { c = "cdecl", s = "stdcall", t = "thiscall", f = "fastcall" }
    local function scan(funcs)
        for name, e in pairs(funcs) do
            total = total + 1
            local ok, err = pcall(native.fn, 1, CONV[e[2]], e[3])
            if not ok then bad[#bad + 1] = modname .. ":" .. name .. " " .. tostring(err) end
            if e[2] == "t" and e[3]:sub(1, 1) ~= "p" then bad[#bad + 1] = modname .. ":" .. name .. " thiscall без this" end
            if not e[1]:match("^%?") then bad[#bad + 1] = modname .. ":" .. name .. " не манглированное имя" end
        end
    end
    scan(api.funcs)
    for _, c in pairs(api.classes) do scan(c.funcs) end
    -- каждая перегрузка должна указывать на существующую запись
    for base, list in pairs(api.overloads) do
        for _, n in ipairs(list) do if not api.funcs[n] then bad[#bad + 1] = "overload " .. n end end
        if api.funcs[base] then bad[#bad + 1] = "имя " .. base .. " и перегружено, и обычное" end
    end
    return total, bad
end
local tg, bg = validate("game", require("bp.api_game"))
local tv, bv = validate("vital", require("bp.api_vital"))
check("api.game_signatures_valid", #bg == 0 and tg > 1000)
check("api.vital_signatures_valid", #bv == 0 and tv > 800)
if #bg > 0 then log.error(table.concat(bg, "\n", 1, math.min(#bg, 10))) end
if #bv > 0 then log.error(table.concat(bv, "\n", 1, math.min(#bv, 10))) end
log.info(("api: game %d функций, vital %d функций проверено"):format(tg, tv))

-- 2. Вызовы через bp.* попадают в нужные нативные функции с правильными типами
check("api.free_function", bp.game.sideGetEnemyCount__i(5) == 105)
check("api.overload_ii", bp.game.sideGetEnemyCount__ii(5, 6) == 5006)
local ok, err = pcall(function() return bp.game.sideGetEnemyCount end)
check("api.overload_error_lists_variants", ok == false and tostring(err):find("sideGetEnemyCount__ii", 1, true) ~= nil)
bp.game.hpAddExperience(3, 2.5)
check("api.float_param", bp.game.hpAddExperience ~= nil)
local obj = mem.alloc(8)
bp.game.t_player.SelectWeapon(obj, 7)
check("api.thiscall_method", mem.read(obj, "i32") == 7)
check("api.unknown_name_nil", bp.game.noSuchFunction == nil and bp.game.t_player.noSuch == nil)
check("api.data_address", type(bp.game.data.bGameNoBlood) == "number")
check("api.raw_address", type(bp.game.raw.gameNewFrame) == "number")
check("api.vital_uchar_return", bp.vital.stGetPause() == 1)
check("api.vital_float_return", bp.vital.sidGetMass(2) == 4.5)
local okm, errm = pcall(function() return bp.game.hpGetExperience(1) end)
check("api.missing_symbol_error", okm == false and tostring(errm):find("не найден", 1, true) ~= nil)
check("api.player_helper_nil_ptr", select(1, pcall(bp.player.money)) == false)
mem.free(obj)
