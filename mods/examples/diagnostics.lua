-- Диагностика: безопасный мод только для чтения. Включён по умолчанию, чтобы при первом запуске
-- убедиться, что хуки работают. Результаты смотрите в bp-lua.log рядом с .asi.
--   консоль:  BPDIAG       — сводка (также на клавише F9)
local function report()
    local lines = {
        ("кадров: %d, dt=%.4f c"):format(time.frame(), time.dt()),
        ("game.dll  base=%s size=%s"):format(tostring(module.base("game.dll")), tostring(module.size("game.dll"))),
        ("vital.dll base=%s size=%s"):format(tostring(module.base("vital.dll")), tostring(module.size("vital.dll"))),
        ("игрок (t_player*): %s"):format(tostring(player.ptr())),
        ("окно игры в фокусе: %s"):format(tostring(input.focused())),
    }
    local ok, paused = pcall(function() return bp.vital.stGetPause() end)
    lines[#lines + 1] = ok and ("stGetPause() = %s, bp.paused() = %s"):format(tostring(paused), tostring(bp.paused()))
                          or ("stGetPause: " .. tostring(paused))
    if player.ptr() then
        local P = bp.player
        local hp = P.body_hp()
        for i = 1, #hp do hp[i] = ("%.2f"):format(hp[i]) end
        lines[#lines + 1] = ("игрок: id=%d жив=%s деньги=%d hp_total=%.3f части=[%s] броня=%.2f"):format(
            P.id(), tostring(P.alive()), P.money(), P.hp_total(), table.concat(hp, " "), P.armor())
        -- Сверка с глобалом, который пишет asidSetPlrPid / сохраняется в gameSave (game.dll+0x7F5670)
        lines[#lines + 1] = ("game.dll+0x7F5670 (plr pid) = %d"):format(mem.read(module.base("game.dll") + 0x7F5670, "i32"))
    end
    -- Сверка с собственной функцией игры «живой локальный игрок» (game.dll+0x10020, cdecl, без аргументов)
    local okg, gp = pcall(native.cdecl, module.base("game.dll") + 0x10020, ">p")
    lines[#lines + 1] = ("игрок по функции игры: %s, по ядру: %s"):format(
        okg and (gp and bp.hex(gp) or "nil") or tostring(gp), player.ptr() and bp.hex(player.ptr()) or "nil")
    for _, l in ipairs(lines) do log.info("[diag] " .. l) end
    console.print("[bp-lua] диагностика записана в bp-lua.log\n")
end

console.register("BPDIAG", function() report() end, "сводка состояния bp-lua")

events.on("init", function() log.info("[diag] init: моды загружены, game.dll=" .. tostring(module.base("game.dll"))) end)
local last_player
events.on("frame", function()
    if time.frame() == 1 then log.info("[diag] первый кадр: хук gameNewFrame работает") end
    local p = player.ptr()
    if p ~= last_player then
        log.info(("[diag] игрок: %s"):format(p and bp.hex(p) or "нет (меню/загрузка)"))
        last_player = p
    end
    if input.pressed(input.VK.F9) then report() end
end)
events.on("launch", function() log.info("[diag] событие launch (gameLaunch)") end)
events.on("load",   function() log.info("[diag] событие load (gameLoad)") end)
events.on("save",   function() log.info("[diag] событие save (gameSave)") end)
events.on("kill",   function(k) log.info(("[diag] событие kill: %s sid=%d weapon=%d extra=%d"):format(k.type, k.sid, k.weapon, k.extra)) end)
