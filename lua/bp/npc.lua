-- NPC: создание (как это делает игра), свойства при создании, состояния ИИ.
--
-- Игра создаёт сущности так (городской спавнер game.dll+0xBE210 и др.):
--   pid = EN_GetFreePID(1); buf = pwNewInitBuffer('enpc'); pwSetBufferLong(buf, "pid", pid) …
--   "flags", "the origin" (вектор), "Init State", "Scenary ID" (= SID: имя и модель), "Partol Marks" ("smid;метка")
--   stCreateEntity(0, buf); pwDeleteInitBuffer(buf)
-- Ядро перехватывает stCreateEntity: событие "entity_create" {buf, type} до создания (свойства можно поменять,
-- ev.cancel = true — отменить) и "entity_created" {buf, type, id} после.
--
--   events.on("entity_create", function(ev)
--       if ev.type == "enpc" and bp.npc.prop(ev.buf, "Init State") == bp.npc.STATE.passer then
--           bp.npc.set_prop(ev.buf, "Scenary ID", police_sid)          -- прохожий станет полицейским
--           bp.npc.set_prop(ev.buf, "Init State", bp.npc.STATE.police)  -- и пойдёт патрулировать
--       end
--   end)
local K = require("bp.known")
local E = require("bp.entity")
local N = {}

-- Состояния t_npc (+0x938, t_npc::AutomatFrame); прочие номера — боевые состояния t_mhitman
-- Все состояния (docs/reverse-notes.md «Состояния ИИ пеших»): обработчики кадра t_npc / t_mhitman
N.STATE = {
    init = 1, stay = 1, patrol = 2, duty = 3, sit_chair = 4, passer = 5, sleep = 6,
    combat = 12, search = 13, cover = 14, duty_attack = 15, plr_talk = 17, wait_enemy = 19, freeze = 20,
    afraid = 22, bar_drunk = 23, police = 24, char_talk = 25, run_from_grenade = 27, dialog = 29,
    driver = 30, init_dead = 31, hostage = 32, hostage_dialog = 33, grenade = 34, hide = 35,
    move_to = 36,       -- обработчика нет: идёт по своей программе, состояние не вмешивается (для путей мозга)
    garden_work = 38, dance = 39, victim = 41, fire_animal = 42, driver_out = 44, stay_and_fire = 46,
    eavesdrop = 47, passer_talk = 48, loop_anim = 49,
}
-- Сигналы t_npc: в патруле полицейского сигнал 1 — тревога и бой (состояние 12)
N.SIGNAL = { alarm = 1, shot = 4 }

-- ---------------------------------------------------------------- буфер свойств
function N.prop(buf, name) return bp.vital.pwGetBufferLong(buf, name) end
function N.set_prop(buf, name, v) bp.vital.pwSetBufferLong(buf, name, math.tointeger(v) or math.floor(v)) end
function N.prop_vec(buf, name)
    local out = E.vec(0, 0, 0)
    bp.vital.pwGetBufferVector(buf, name, out)
    local v = mem.read(out, "f32", 3)
    return v[1], v[2], v[3]
end
function N.set_prop_vec(buf, name, x, y, z) bp.vital.pwSetBufferVector(buf, name, E.vec(x, y, z)) end
function N.set_prop_str(buf, name, s) bp.vital.pwSetBufferStr(buf, name, s) end
function N.buf_type(buf)
    local t = bp.vital.pwGetBufferType(buf) & 0xFFFFFFFF
    return string.char((t >> 24) & 0xFF, (t >> 16) & 0xFF, (t >> 8) & 0xFF, t & 0xFF)
end

-- ---------------------------------------------------------------- создание
-- bp.npc.spawn{ sid = …, x, y, z (или pos = {x, y, z}), state = N.STATE.passer, marks = "smid;метка",
--               type = "enpc", flags = 0 } -> id новой сущности или nil
function N.spawn(o)
    local x, y, z = o.x, o.y, o.z
    if o.pos then x, y, z = o.pos[1] or o.pos.x, o.pos[2] or o.pos.y, o.pos[3] or o.pos.z end
    local pid = bp.vital.EN_GetFreePID(1)
    if not pid or pid <= 0 then return nil end
    local buf = bp.vital.pwNewInitBuffer(K.fourcc(o.type or "enpc"))
    if not buf then return nil end
    N.set_prop(buf, "pid", pid)
    N.set_prop(buf, "flags", o.flags or 0)
    N.set_prop_vec(buf, "the origin", x, y, z)
    N.set_prop(buf, "Init State", o.state or N.STATE.passer)
    if o.sid then N.set_prop(buf, "Scenary ID", o.sid) end
    if o.marks then N.set_prop_str(buf, "Partol Marks", o.marks) end
    bp.vital.stCreateEntity(0, buf)
    bp.vital.pwDeleteInitBuffer(buf)
    return E.get(pid) and pid or nil
end

-- Убрать сущность из мира (как игра убирает прохожих и тела)
function N.remove(p) if E.valid(p) then bp.vital.EN_RemoveFromScene(p) end end

-- ---------------------------------------------------------------- ИИ
function N.state(p) return mem.read(p + K.entity.state, "i32") end
function N.alert(p) return mem.read(p + K.entity.alert, "u8") end
-- Идти к точке: кратчайший путь и программа ходьбы (t_mhitman::ScriptAddCmd(1, точка) — aiGetShortestPath +
-- MakeGoProgram). run = true — бегом (тревога +0x6488 = 2). Текущая программа NPC сбрасывается.
function N.go_to(p, x, y, z, run)
    if not E.valid(p) then return false end
    bp.game.t_walkunit.prgClear(p, 0)
    if run ~= nil then mem.write(p + K.entity.alert, "u8", run and 2 or 0) end
    return bp.game.t_mhitman.ScriptAddCmd(p, 1, E.vec(x, y, z)) ~= 0
end

-- Таблица врагов юнита (+0x94C, записи по 0x4C, +0 — индекс врага; число — +0xAC8)
local ENEMY_SIZE = 0x4C
function N.enemies(p)
    if not E.valid(p) then return {} end
    local n = mem.read(p + K.entity.enemy_count, "i32")
    local out = {}
    for i = 0, math.min(n, 16) - 1 do out[#out + 1] = mem.read(p + K.entity.enemies + i * ENEMY_SIZE, "i32") end
    return out
end
function N.has_enemy(p, id)
    for _, e in ipairs(N.enemies(p)) do if e == id then return true end end
    return false
end
-- Убрать врага id из таблицы юнита (остальные записи сдвигаются, как в t_walkunit::UpdateEnemyTable)
function N.forget_enemy(p, id)
    if not E.valid(p) then return false end
    local n = mem.read(p + K.entity.enemy_count, "i32")
    local base = p + K.entity.enemies
    local i, removed = 0, false
    while i < n and i < 16 do
        if mem.read(base + i * ENEMY_SIZE, "i32") == id then
            n = n - 1
            if i < n then mem.copy(base + i * ENEMY_SIZE, base + n * ENEMY_SIZE, ENEMY_SIZE) end
            removed = true
        else
            i = i + 1
        end
    end
    if removed then mem.write(p + K.entity.enemy_count, "i32", n) end
    return removed
end
-- Бой: юнит запоминает врага и переходит в боевое состояние t_mhitman (12) — так прохожий «боевой» модели
-- отвечает на угрозу (t_npc::SignalPasserBy). Есть ли у него чем стрелять, решает модель.
function N.fight(p, enemy)
    if not E.valid(p) then return false end
    E.set_enemy(p, enemy)
    bp.game.t_walkunit.prgClear(p, 0)
    mem.write(p + K.entity.alert, "u8", 2)
    E.set_state(p, N.STATE.combat)
end

-- Убрать прохожего из менеджера прохожих игры: игра его больше не удалит и не посчитает (следить — самому)
function N.release_passer(id)
    if module.base("game.dll") ~= K.passers.game_base then return false end
    bp.vital.List_DelByData(K.passers.list, id)
    return true
end

-- Бежать/идти к точке путём по навигационной сетке меша, на котором стоит NPC, — как ищет путь заложник
-- (t_npc::StateHostage: aiWideSetMode, WindowToLocalOrigin, aiAStarSearch, aiPathAddNode, aiPathSmooth,
-- MakeGoProgram). В отличие от go_to, путь находится и в городе. Состояние NPC не меняется (прохожий не
-- перепланирует, пока у него есть программа). opts: run (true), ready (true — боевая стойка).
local node_buf, count_buf, vert_buf, path_buf
function N.run_to(p, x, y, z, opts)
    if not E.valid(p) then return false, "сущность удалена" end
    opts = opts or {}
    local smid = mem.read(p + K.entity.nav_mesh, "u16")
    if smid == 0 then return false, "нет меша" end
    local sm = mem.read(bp.vital.data.SmPtr + smid * 4, "ptr")
    if not sm then return false, "нет меша " .. smid end
    node_buf = node_buf or mem.alloc(0x800)
    count_buf = count_buf or mem.alloc(8)
    local unipath = bp.vital.data.unipath
    -- Общая сетка ядра (nav): путь через любые части уровня (у движка — только внутри одной: NPC вставали на
    -- границах частей и «бегали на месте»). Точки мира — в путь движка (aiPathAddVertex), дальше — его же ходьба.
    if nav and nav.path and opts.global ~= false then
        local fx, fy, fz = E.pos(p)
        local ok, pts = pcall(nav.path, fx, fy, fz, x, y, z)
        if ok and pts and #pts >= 3 then
            local n = math.min(#pts // 3, 1000)
            path_buf = path_buf or mem.alloc(12 * 1000)
            for i = 0, n - 1 do mem.write(path_buf + i * 12, "f32", pts[i * 3 + 1], pts[i * 3 + 2], pts[i * 3 + 3]) end
            bp.vital.aiPathClear(unipath)
            bp.vital.aiPathAddVertex__ppi(unipath, path_buf, n)
            local count = mem.read(unipath + 0x4000, "i32")
            if count > 0 then
                bp.game.t_walkunit.prgClear(p, 0)
                bp.game.t_walkunit.MakeGoProgram(p, p + K.entity.origin, unipath, 0, count,
                    opts.run == false and K.move.walk or K.move.run, 0x101,
                    opts.ready == false and K.move.torso_calm or K.move.torso_ready, 0)
                N.last_path = { global = true, points = n }
                return true
            end
        end
    end
    local vparam = bp.vital.data.ai_SearchVParam
    bp.vital.aiWideSetMode(30, 30, 1)
    bp.vital.t_staticmesh.WindowToLocalOrigin(sm, E.vec(x, y, z), vparam)
    mem.write(count_buf, "i32", 0)
    bp.vital.aiAStarSearch(smid, E.id(p), mem.read(p + K.entity.nav_node, "u16"), node_buf, count_buf)
    bp.vital.aiPathClear(unipath)
    local n = mem.read(count_buf, "i32")
    if n > 0 then bp.vital.aiPathAddNode(unipath, smid, node_buf, n) end
    bp.vital.aiPathSmooth(unipath)
    -- Цель в другой части уровня: сетка (и A*) у каждой части своя, путь кончается у её края — без этого NPC
    -- застревает на границе. Дописать прямой отрезок через границу к цели (точка мира, меш 0); в новой части
    -- навигатор (застрял / дошёл) построит путь уже по её сетке.
    local tsm = bp.vital.wldGetSMIDbyPoint(E.vec(x, y, z))
    if tsm and tsm ~= 0 and tsm ~= smid and opts.cross ~= false then
        vert_buf = vert_buf or mem.alloc(12)
        mem.write(vert_buf, "f32", x, y, z)
        bp.vital.aiPathAddVertex__ppi(unipath, vert_buf, 1)
        N.last_cross = { from = smid, to = tsm }
    else
        N.last_cross = nil
    end
    local count = mem.read(unipath + 0x4000, "i32")
    if count <= 0 then return false, "путь не найден" end
    bp.game.t_walkunit.prgClear(p, 0)
    bp.game.t_walkunit.MakeGoProgram(p, p + K.entity.origin, unipath, 0, count,
        opts.run == false and K.move.walk or K.move.run, 0x101,
        opts.ready == false and K.move.torso_calm or K.move.torso_ready, 0)
    return true
end

-- Остановиться и держать цель на мушке: враг в таблице, тревога, без программы движения. В состоянии прохожего
-- стрельбы нет (стреляют боевые состояния t_mhitman), поэтому NPC только целится.
function N.aim_at(p, target)
    if not E.valid(p) then return false end
    bp.game.t_walkunit.prgClear(p, 0)
    E.set_enemy(p, target)
    mem.write(p + K.entity.alert, "u8", 2)
    pcall(bp.game.t_walkunit.SetWpnInHandFlag, p)
end

-- Бежать за игроком — родная логика заложника (t_npc::StateHostage, состояние 32): раз в несколько шагов путь
-- до игрока по навигационной сетке меша (aiAStarSearch — работает и там, где go_to не находит путь), бегом.
-- follow(p, true) запоминает прежнее состояние, follow(p, false) его возвращает.
local followers = {}       -- [юнит] = прежнее состояние
function N.follow(p, on)
    if not E.valid(p) then followers[p] = nil; return false end
    if on then
        if followers[p] == nil then followers[p] = N.state(p) end
        mem.write(p + K.entity.hostage_follow, "i32", 1)
        mem.write(p + K.entity.hostage_goal, "f32", 1e9, 1e9, 1e9)   -- сразу пересчитать путь
        bp.game.t_walkunit.prgClear(p, 0)
        E.set_state(p, N.STATE.hostage)
    else
        local prev = followers[p]
        followers[p] = nil
        mem.write(p + K.entity.hostage_follow, "i32", 0)
        bp.game.t_walkunit.prgClear(p, 0)
        if prev and prev ~= N.STATE.hostage then E.set_state(p, prev) end
    end
end
function N.following(p) return followers[p] ~= nil end
-- забыть попутчиков, которых уже нет в мире
function N.prune()
    for p in pairs(followers) do if not E.valid(p) then followers[p] = nil end end
end

-- Испугаться и убегать (родное состояние t_npc «Afraid», 22)
function N.flee(p)
    if not E.valid(p) then return false end
    bp.game.t_walkunit.prgClear(p, 0)
    mem.write(p + K.entity.alert, "u8", 2)
    E.set_state(p, N.STATE.afraid)
end

-- Разговор с игроком — как у игры (сообщение 0x8075 юниту, game.dll t_npc): остановиться (prgClear) и перейти в
-- состояние «разговор с игроком» (17): NPC поворачивается к Солу и играет анимации разговора. Состояние само
-- выходит через 15 с после K.entity.talk_time — talk(p, true) раз в несколько секунд продлевает его.
-- talk(p, false) — вернуть прежнее состояние (обычно прохожий).
local talkers = {}         -- [юнит] = прежнее состояние
function N.talk(p, on)
    if not E.valid(p) then talkers[p] = nil; return false end
    local now = mem.read(bp.vital.data.DrawFrameTime, "f32")
    if on then
        if talkers[p] == nil then
            local st = N.state(p)
            talkers[p] = st ~= N.STATE.plr_talk and st or N.STATE.passer
            bp.game.t_walkunit.prgClear(p, 0)
            E.set_state(p, N.STATE.plr_talk)
        elseif N.state(p) ~= N.STATE.plr_talk then
            bp.game.t_walkunit.prgClear(p, 0)
            E.set_state(p, N.STATE.plr_talk)
        end
        mem.write(p + K.entity.talk_time, "f32", now)
    else
        local prev = talkers[p]
        talkers[p] = nil
        if prev and N.state(p) == N.STATE.plr_talk then
            bp.game.t_walkunit.prgClear(p, 0)
            E.set_state(p, prev)
        end
    end
    return true
end

-- Успокоить: сбросить программу, тревогу и список врагов (+0xAC8 — их число)
function N.calm(p, state)
    if not E.valid(p) then return false end
    bp.game.t_walkunit.prgClear(p, 0)
    mem.write(p + K.entity.alert, "u8", 0)
    mem.write(p + K.entity.enemy_count, "i32", 0)
    if state then E.set_state(p, state) end
end

return N
