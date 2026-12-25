-- Улучшение оружия (вкладка игры «Модификация»: сам Сол или мастер).
--
-- Набор улучшения — предмет с параметром "*upgrade sid" = базовый SID оружия, к которому он подходит
-- (vital sidGetClosestSID оружия), и параметром "#…" — что он улучшает (Rate of Fire, Reload, Accuracy, Magazine,
-- Range, Wear, Scope) с уровнем. Два набора на одну характеристику игра не ставит.
-- Окно игры отправляет запрос msgSendOutside(3, 0x801F, &запрос, режим) (Xenus+0x53F41), его разбирает game.dll
-- (+0x15826): режим 1 — собрать (+0xCB3A0), 0 — разобрать (+0xCB0C0, наборы возвращаются в инвентарь).
-- Запрос (как 0x5B583708 у Xenus): +0 SID оружия, +4..+0x14 до пяти SID наборов, +0x18 кто улучшает (0x20 — сам
-- Сол, иначе номер мастера), +0x1C результат (игра ставит 1, если работа сделана).
-- Своими руками часть улучшений может не получиться: шанс s²·0.00006 + 0.51875 (s — «Опыт работы руками», 0..100);
-- у мастера — всегда, цена — gameGetUpgradePrice (у Сола 0).
local I = require("bp.inventory")
local E = require("bp.entity")
local U = {}
U.SELF = 0x20

local function has(sid, key) return bp.vital.sidIsParamExist(sid, key) ~= 0 end
function U.base(sid) return bp.vital.sidGetClosestSID(sid) end
function U.is_kit(sid) return has(sid, "*upgrade sid") end
function U.kit_target(kit)                       -- базовый SID оружия, к которому подходит набор
    return math.floor((bp.vital.sidGetParamValueByName(kit, "*upgrade sid") or 0) + 0.5)
end
function U.fits(kit, weapon) return U.is_kit(kit) and U.kit_target(kit) == U.base(weapon) end
function U.upgradable(weapon) return (bp.game.upgradeIsUpgradable(weapon) or 0) ~= 0 end

local key_buf
-- Что улучшает набор: { {key = "#Rate of Fire", name = "Скорострельность"}, … }
function U.kit_params(kit)
    key_buf = key_buf or mem.alloc(256)
    local out = {}
    for i = 0, math.min(bp.vital.sidGetParamsCount(kit) or 0, 32) - 1 do
        mem.write(key_buf, "u8", 0)
        bp.vital.sidGetParamKeyName(kit, i, key_buf)
        local k = mem.read_string(key_buf, 255)
        if k:sub(1, 1) == "#" then
            out[#out + 1] = { key = k, name = I.PARAM_NAMES[k:sub(2):lower()] or k:sub(2) }
        end
    end
    return out
end
-- Улучшенные характеристики оружия: { {key, name, level}, … } (уровень 0 — не улучшено)
function U.levels(weapon)
    key_buf = key_buf or mem.alloc(256)
    local out = {}
    for i = 0, math.min(bp.vital.sidGetParamsCount(weapon) or 0, 32) - 1 do
        mem.write(key_buf, "u8", 0)
        bp.vital.sidGetParamKeyName(weapon, i, key_buf)
        local k = mem.read_string(key_buf, 255)
        if k:sub(1, 1) == "#" then
            out[#out + 1] = { key = k, name = I.PARAM_NAMES[k:sub(2):lower()] or k:sub(2),
                              level = (bp.game.upgradeGetParameterLevel(weapon, i) or 0) & 0xFF }
        end
    end
    return out
end
-- Наборы в инвентаре, подходящие оружию
function U.kits_for(weapon, owner)
    local out = {}
    for _, it in ipairs(I.list(owner or bp.player.id())) do
        if it.sid ~= weapon and U.fits(it.sid, weapon) then out[#out + 1] = it end
    end
    return out
end

local desc_buf
function U.description(sid)
    desc_buf = desc_buf or mem.alloc(1024)
    mem.write(desc_buf, "u8", 0)
    bp.game.upgradeGetSidDescStr(sid, desc_buf)
    local s = mem.read_string(desc_buf, 1000)
    return s ~= "" and console.decode(s) or nil
end

local req
local function request(weapon, kits, who)
    req = req or mem.alloc(0x40)
    for o = 0, 0x3C, 4 do mem.write(req + o, "u32", 0) end
    mem.write(req, "u32", weapon or 0)
    for k = 1, math.min(5, #(kits or {})) do mem.write(req + k * 4, "u32", kits[k]) end
    mem.write(req + 0x18, "u32", who or U.SELF)
    return req
end
function U.price(who, weapon, kits)
    if (who or U.SELF) == U.SELF then return 0 end
    local r = request(weapon, kits, who)
    return bp.game.gameGetUpgradePrice(who, weapon, r + 4) or 0
end
function U.chance(who) return I.upgrade_chance(who ~= nil and who ~= U.SELF and who ~= 0) end

-- Собрать: оружие + наборы (SID). -> true, если игра отметила работу сделанной (+0x1C), и SID оружия после неё
function U.apply(weapon, kits, who)
    local r = request(weapon, kits, who)
    bp.vital.msgSendOutside(3, 0x801F, r, 1)
    return mem.read(r + 0x1C, "u32") ~= 0, mem.read(r, "u32")
end
-- Разобрать: снять все улучшения, наборы вернутся в инвентарь (своими руками — с шансом)
function U.disassemble(weapon, who)
    local r = request(weapon, nil, who)
    bp.vital.msgSendOutside(3, 0x801F, r, 0)
    return mem.read(r + 0x1C, "u32") ~= 0
end

-- Всё о наборе для окна: { weapon = SID базового оружия, weapon_name, params = {"Перезарядка", …}, value = "*value",
-- desc = строка игры } или nil, если это не набор
function U.kit_info(kit)
    if not U.is_kit(kit) then return nil end
    local w = U.kit_target(kit)
    local names = {}
    for _, p in ipairs(U.kit_params(kit)) do names[#names + 1] = p.name end
    local v = has(kit, "*value") and bp.vital.sidGetParamValueByName(kit, "*value") or nil
    return { weapon = w, weapon_name = w > 0 and E.sid_name(w) or nil, params = names, value = v, desc = U.description(kit) }
end

function U.name(sid) return E.sid_name(sid) end
return U
