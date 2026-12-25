-- Стрельба NPC (ядро, src/combat.cpp): своя логика вместо родной FireFrame (у enpc, mhtm и солдат robo) — реакция,
-- очереди, подавление, стрельба на подавление; ПОПАДАНИЯ — модель: вероятность попасть (мастерство × дальность оружия ×
-- движение × присел × прицелился / отдача × подавление × темнота × сложность × видно ли тело из-за укрытия) и часть тела
-- по весам (голова / грудь / живот / руки / ноги). Исполнение — родное (оружие, пуля, анимации, звук, урон по части).
--   bp.combat.set(ключ, значение)     — acc, acc_elite, range_pistol/shotgun/auto/rifle, acc_moving, w_head, …
--   bp.combat.side_skill(фракция, k)  — меткость фракции (× к вероятности)
--   bp.combat.unit_skill(номер, k|nil)
-- Консоль: COMBAT — статистика; COMBAT on | off; COMBAT set <ключ> <значение>; COMBAT skill <фракция> <k>.
local M = {}

-- меткость фракций по умолчанию (× к базовой вероятности попасть)
M.SIDE_SKILL = {
    [1] = 1.15,   -- официалы (армия)
    [2] = 1.0,    -- партизаны
    [3] = 0.95,   -- наркомафия
    [4] = 0.85,   -- бандиты
    [5] = 0.8,    -- индейцы
    [6] = 1.3,    -- ЦРУ
    [7] = 0.6,    -- мирные
    [8] = 1.0,    -- полиция
    [12] = 0.8,   -- «личная обида» (мирный с оружием)
}

function M.available() return combat ~= nil and combat.enabled ~= nil end
function M.set(k, v) if combat then return combat.set(k, v) end end
function M.side_skill(side, k) M.SIDE_SKILL[side] = k; if combat and combat.side_skill then combat.side_skill(side, k) end end
function M.unit_skill(id, k) if combat and combat.unit_skill then combat.unit_skill(id, k) end end

local function apply()
    if not (combat and combat.side_skill) then return end
    for side, k in pairs(M.SIDE_SKILL) do combat.side_skill(side, k) end
end
apply()
-- ВЫКЛЮЧЕНО по умолчанию: своя стрельба ломала звук / модель оружия (выстрел в обход родной очереди игры) и вызывала
-- не те реплики. Включить для проверки — COMBAT on. Переделывается в общей системе ИИ.
M.DEFAULT_ON = false
if combat and combat.enable then combat.enable(M.DEFAULT_ON) end

console.register("COMBAT", function(args)
    if not M.available() then return "стрельба NPC: ядро старое (нет combat) — родная" end
    local w = {}
    for x in (args or ""):gmatch("%S+") do w[#w + 1] = x end
    if w[1] == "on" then combat.enable(true); return "стрельба NPC: своя"
    elseif w[1] == "off" then combat.enable(false); return "стрельба NPC: родная (как в игре)"
    elseif w[1] == "set" and w[2] and tonumber(w[3]) then
        return combat.set(w[2], tonumber(w[3])) and ("%s = %s"):format(w[2], w[3]) or ("нет такого ключа: " .. w[2])
    elseif w[1] == "skill" and tonumber(w[2]) and tonumber(w[3]) then
        M.side_skill(tonumber(w[2]), tonumber(w[3]))
        return ("меткость фракции %s: × %s"):format(w[2], w[3])
    end
    local s = combat.stats()
    local shots = (s.hits or 0) + (s.misses or 0)
    local parts = {}
    if s.parts then
        local total = 0
        for _, n in pairs(s.parts) do total = total + n end
        for name, n in pairs(s.parts) do
            if n > 0 then parts[#parts + 1] = ("%s %d%%"):format(name, math.floor(n * 100 / math.max(1, total) + 0.5)) end
        end
    end
    return ("COMBAT on | off | set <ключ> <знач.> | skill <фракция> <k> — %s; выстрелов %d, попаданий %d%% (по Солу: %d из %d, %d%%); " ..
        "части: %s; очередей вслепую %d, перезарядок %d, ждали реакции %d; кадров боя %d (своих %d, солдат %d, разворот — родной %d)")
        :format(combat.enabled() and "своя" or "родная", shots, math.floor((s.hits or 0) * 100 / math.max(1, shots) + 0.5),
        s.hits_player or 0, s.at_player or 0, math.floor((s.hits_player or 0) * 100 / math.max(1, s.at_player or 0) + 0.5),
        #parts > 0 and table.concat(parts, ", ") or "—", s.blind, s.reloads, s.held_reaction, s.frames, s.own,
        s.soldier_frames or 0, s.turning)
end)

return M
