-- Экспериментальное включение встроенной физики падения персонажей BP-LUA.
if bp.netgame and bp.netgame.singleplayer_only("ragdoll_experimental") then return end
local ragdoll = bp.ragdoll
if type(ragdoll) ~= "table" or type(ragdoll.enabled) ~= "function" then
    log.warn("[ragdoll_experimental] Требуется совместимое ядро BP-LUA с поддержкой ragdoll")
    return
end
local was_enabled = ragdoll.enabled()
ragdoll.enabled(true)
log.info("[ragdoll_experimental] Рэгдолл включён. RAGDOLL off — отключить до перезагрузки модов.")
events.on("shutdown", function()
    if not was_enabled then ragdoll.enabled(false) end
end)
