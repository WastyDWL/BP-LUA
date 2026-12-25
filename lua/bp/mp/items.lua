-- Предметы игрока мультиплеера (bp.mpitems): что дать — решает сервер (giveWeapon / giveAmmo в ресурсе), клиент
-- выполняет служебное событие __give родным кодом игры.
--   __give("weapon", SID) — оружие в инвентарь (игра заводит свой экземпляр — новый SID) и в руки (SelectWeapon)
--   __give("ammo", вид)   — 100 патронов к оружию в руках и зарядить их, как t_player::svNetBuy('X', вид)
--                           (0x6206F374: upgradeGetBulletSID(базовый SID, вид), stInventoryAdd(…, 100),
--                           sidSetParamValueByNameLo(оружие, "*bullet sid", патрон)); оружие — +0x1A134 героя
-- Итог — событие "mp_give"(что, успех, текст) (окна модов показывают его).
local K = require("bp.known")
local M = {}

local function player()
    local ok, p = pcall(bp.player.ptr)
    if ok and p and p ~= 0 then return p end
end

local name_buf
local function set_param(sid, name, v)
    name_buf = name_buf or mem.alloc(64)
    mem.write_string(name_buf, name)
    bp.vital.sidSetParamValueByNameLo(sid, name_buf, v)
end

function M.give_weapon(sid)
    local p = player()
    if not p or not bp.player.alive() then return false, "игрок мёртв" end
    local id = bp.player.id()
    local had = {}
    for _, x in ipairs(bp.inventory.list(id)) do had[x.sid] = true end
    bp.vital.stInventoryAdd(id, sid, 1, 0)
    local new, name
    for _, x in ipairs(bp.inventory.list(id)) do if not had[x.sid] then new, name = x.sid, x.name end end
    if not new then return false, "не удалось положить в инвентарь" end
    pcall(bp.game.t_player.SelectWeapon, p, new)
    return true, name or ("SID " .. sid)
end

function M.give_ammo(kind)
    local p = player()
    if not p or not bp.player.alive() then return false, "игрок мёртв" end
    local wsid = mem.read(p + K.player.weapon_item, "i32")
    if not wsid or wsid <= 0 then return false, "нет оружия в руках" end
    local base = bp.vital.sidGetClosestSID(wsid)
    local bullet = bp.game.upgradeGetBulletSID(base, kind or 0)
    if not bullet or bullet <= 0 then return false, "к этому оружию нет таких патронов" end
    bp.vital.stInventoryAdd(bp.player.id(), bullet, 100, 0)
    set_param(wsid, "*bullet sid", bullet)
    return true, "патроны: 100"
end

-- лицензия от сервера: номер в опыте героя (bp.mp.names.licenses), есть / нет — так же, как игра (hpSetExperience)
require("bp.mp.client").on("__license", function(exp, on)
    exp = math.tointeger(exp)
    if not exp or not bp.player.ptr() then return end
    local ok, err = pcall(bp.game.hpSetExperience, exp, on and 1.0 or 0.0)
    local name = "#" .. exp
    local N = require("bp.mp.names")
    for k, l in pairs(N.licenses) do
        if l.exp == exp then
            local rs = l.name
            local buf = mem.alloc(256)
            if pcall(bp.vital.resGetString, (bp.vital.stGetLanguage() << 24) | l.res, buf, 0) then
                local s = mem.read_string(buf); if s and s ~= "" then rs = console.decode(s) end   -- ресурсы — cp1251
            end
            mem.free(buf)
            name = k .. " (" .. rs .. ")"
        end
    end
    log.info(("[mpitems] лицензия %s: %s%s"):format(name, on and "есть" or "нет", ok and "" or (" — ошибка: " .. tostring(err))))
    events.emit("mp_license", exp, on)
end)

require("bp.mp.client").on("__give", function(what, a)
    local ok, res, text
    if what == "weapon" then ok, res, text = pcall(M.give_weapon, math.tointeger(a) or 0)
    elseif what == "ammo" then ok, res, text = pcall(M.give_ammo, math.tointeger(a) or 0)
    else return end
    if not ok then res, text = false, tostring(res) end
    log.info(("[mpitems] сервер выдал %s %s: %s"):format(what, tostring(a), res and tostring(text) or ("нет — " .. tostring(text))))
    events.emit("mp_give", what, res, text)
end)

return M
