-- SID — номер записи «сценария» игры: у предметов, машин, персонажей. Запись хранит имя, модель (внешность),
-- малую модель (иконка, портрет) и параметры. Таблица записей — в vital.dll (K.sid).
--
--   bp.sid.name(sid), bp.sid.model(sid), bp.sid.small_model(sid) — строки записи (с учётом родителя)
--   bp.sid.record(sid) -> адрес записи или nil;  bp.sid.parent(sid) -> SID шаблона (0 — сама шаблон)
--   bp.sid.clone(src, { name = "Угонщик" }) -> новый SID: та же внешность и параметры, своё имя. Персонаж с таким
--       SID (bp.npc.spawn{ sid = … }) выглядит как исходный, но это уже не он: квестовые диалоги и скрипты игры,
--       привязанные к номеру исходного SID, на него не действуют. Повторный вызов с тем же именем возвращает
--       прежний SID (запись живёт в памяти игры и переживает перезагрузку скриптов).
--   bp.sid.clone(src, { name = "…", model = "actors\kir_hero.rf2;actors\myers_red.skn" }) — со своей моделью
--       (строка модели, как у игры: «модель.rf2[;скин.skn]» — так t_player::GetModelName даёт скин команды).
local K = bp.known.sid
local M = {}

local table_addr
local function tbl()
    if table_addr then return table_addr end
    local f = module.proc("vital.dll", "sidGetName")
    if not f then error("bp.sid: vital.dll!sidGetName не найдена", 3) end
    -- mov eax, [eax*4 + таблица] — адрес таблицы прямо в коде (с учётом перемещения модуля)
    if mem.read(f + K.code_off - 3, "u8") ~= 0x8B then error("bp.sid: неожиданный код sidGetName", 3) end
    table_addr = mem.read(f + K.code_off, "u32")
    return table_addr
end

local function slot(sid) return tbl() + sid * 4 end
function M.record(sid)
    if type(sid) ~= "number" or sid <= 0 or sid >= K.max then return nil end
    local r = mem.read(slot(sid), "u32")
    return r ~= 0 and r or nil
end
function M.parent(sid)
    local r = M.record(sid)
    return r and mem.read(r + K.parent, "i16") or nil
end
-- запись, из которой берутся строки (у экземпляров — запись шаблона)
local function base_record(sid)
    local r = M.record(sid)
    if not r then return nil end
    local p = mem.read(r + K.parent, "i16")
    if p ~= 0 then r = M.record(p) end
    return r
end
local function str(sid, off)
    local r = base_record(sid)
    if not r then return nil end
    local p = mem.read(r + off, "u32")
    if p == 0 then return nil end
    return mem.read_string(p, 255)
end
function M.name(sid) local s = str(sid, K.name); return s and console.decode(s) or nil end
function M.model(sid) return str(sid, K.model) end
function M.small_model(sid) return str(sid, K.small_model) end

-- строка в памяти игры (memNew: не освобождается при перезагрузке скриптов)
local function game_string(s)
    local p = bp.vital.memNew(#s + 1)
    mem.write_string(p, s)
    return p
end

function M.clone(src, opts)
    opts = opts or {}
    local from = base_record(src)
    if not from then error("bp.sid.clone: нет записи SID " .. tostring(src), 2) end
    local name = opts.name or M.name(src)
    local name_cp = console.encode(name)
    local model = opts.model or M.model(src)
    -- уже есть такой клон (после перезагрузки скриптов)?
    local free
    for sid = 1, K.max - 1 do
        local r = mem.read(slot(sid), "u32")
        if r == 0 then
            free = free or sid
        elseif mem.read(r + K.parent, "i16") == 0 and mem.read(r + K.clone_mark, "u32") == K.clone_magic then
            local np, mp = mem.read(r + K.name, "u32"), mem.read(r + K.model, "u32")
            if np ~= 0 and mp ~= 0 and mem.read_string(np, 255) == name_cp and mem.read_string(mp, 255) == model then
                return sid
            end
        end
    end
    if not free then error("bp.sid.clone: таблица SID заполнена", 2) end
    local r = bp.vital.memNew(K.rec_size + 4)
    mem.copy(r, from, K.rec_size)
    mem.write(r + K.parent, "i16", 0)
    mem.write(r + K.name, "u32", game_string(name_cp))
    if opts.model then mem.write(r + K.model, "u32", game_string(opts.model)) end
    mem.write(r + K.clone_mark, "u32", K.clone_magic)         -- после записи игры: метка «клон bp-lua»
    mem.write(slot(free), "u32", r)
    log.info(("[bp.sid] SID %d «%s» — клон SID %d"):format(free, name, src))
    return free
end

return M
