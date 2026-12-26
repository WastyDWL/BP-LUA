-- Реестр того, что найдено реверсом и проверено по коду (Steam-сборка: game.dll md5 ef4521e0…).
-- Сюда добавляется всё новое: поля структур, флаги, нативные функции без C++-сигнатуры в экспорте.
-- Подробности и адреса — docs/reverse-notes.md.
--
--   bp.known.natives  — сигнатуры экспортов, которые генератор API не смог описать (экспорт без манглинга).
--                       Подмешиваются в bp.game / bp.vital: bp.vital.stInventoryItemCount(id, sid) работает
--                       так же, как сгенерированные функции.
--   bp.known.entity / car / player — смещения полей (используют bp.entity, bp.car, bp.player)
--   bp.known.flags    — значения флагов
--   bp.known.types    — FourCC типов сущностей (t_entity+8)
local K = {}

-- { имя экспорта, соглашение (c/s/t/f), "параметры>результат" } — формат как в api_*.lua
K.natives = {
    ["vital.dll"] = {
        clGetFocus           = { "clGetFocus", "c", "i>i" },             -- (10) -> индекс игрока в sv_ent
        stInventoryItemCount = { "stInventoryItemCount", "c", "ii>i" },  -- (владелец, SID предмета) -> сколько есть
        sidGetName           = { "sidGetName", "c", "ip>v" },            -- (SID, буфер cp1251) — имя предмета/объекта
        msgSendOutside       = { "msgSendOutside", "c", "iipp>i" },
        -- создание сущностей: буфер свойств класса (см. bp.npc)
        EN_GetFreePID        = { "EN_GetFreePID", "c", "i>i" },          -- (1/2) -> свободный PID (индекс sv_ent)
        EN_RemoveFromScene   = { "EN_RemoveFromScene", "c", "p>v" },     -- #401: убрать сущность из мира
        GetCurTime           = { "GetCurTime", "c", ">d" },              -- #1053: время игры, сек
        pwNewInitBuffer      = { "pwNewInitBuffer", "c", "i>p" },        -- #206: (FourCC класса) -> буфер
        pwDeleteInitBuffer   = { "pwDeleteInitBuffer", "c", "p>v" },     -- #208
        pwGetBufferSize      = { "pwGetBufferSize", "c", "p>i" },        -- размер буфера свойств в байтах: заголовок 'SZ',
                                                                         -- [+8] + [+0xA]; самодостаточен (смещения, строки внутри)
        pwGetBufferLong      = { "pwGetBufferLong", "c", "ps>i" },       -- #210: (буфер, имя) -> число
        pwSetBufferLong      = { "pwSetBufferLong", "c", "psi>v" },      -- #211
        pwSetBufferFloat     = { "pwSetBufferFloat", "c", "psf>v" },     -- #215
        pwSetBufferStr       = { "pwSetBufferStr", "c", "pss>v" },       -- #217
        pwGetBufferVector    = { "pwGetBufferVector", "c", "psp>v" },    -- (буфер, имя, float[3] куда)
        pwSetBufferVector    = { "pwSetBufferVector", "c", "psp>v" },    -- #219
        -- инвентарь (bp.inventory): ячейка {u16 SID, u16 число}, добавление/удаление — через очередь команд
        stInventoryGetCount  = { "stInventoryGetCount", "c", "i>i" },    -- #1000: (владелец) -> 399 или 0
        stInventoryGetItem   = { "stInventoryGetItem", "c", "iipp>v" },  -- #1002: (владелец, ячейка, &SID, &число)
        stInventoryAdd       = { "stInventoryAdd", "c", "iiii>v" },      -- #1003: (владелец, SID, число, 0)
        stInventoryRemove    = { "stInventoryRemove", "c", "iiii>v" },   -- #1004: (владелец, SID, число, 0)
        stInventoryGetMaxWeight = { "stInventoryGetMaxWeight", "c", "i>f" }, -- #1001: (владелец) -> предел веса, кг
        sidGetSmallModel     = { "sidGetSmallModel", "c", "ip>v" },      -- #1062: (SID, буфер) -> имя иконки (+ "_small")
        kmDisable            = { "kmDisable", "c", "i>v" },              -- #47: (1) управление игрой выкл. (окно инвентаря)
        kmEnable             = { "kmEnable", "c", "i>v" },               -- #48: (1) — обратно
        -- время суток (bp.time)
        tdmSetTime           = { "tdmSetTime", "c", "ii>v" },            -- (час 0..23, минута 0..59)
        tdmSetDate           = { "tdmSetDate", "c", "iii>v" },           -- (день, месяц 1..12, год)
    },
    ["game.dll"] = {
        logAddMessage        = { "logAddMessage", "c", "isii>v" },       -- (0, текст cp1251, флаги 1|2 звук, 0)
        -- окно инвентаря (Xenus): так же делает родное окно
        gamecodeUseItem      = { "gamecodeUseItem", "c", "ii>v" },       -- (владелец, SID): оружие — в руки, прочее — использовать
        gamecodeGetAmountOfMoney = { "gamecodeGetAmountOfMoney", "c", "i>i" }, -- #57: (владелец) -> деньги
        gameGetMass          = { "gameGetMass", "c", "i>f" },            -- (SID) -> масса, кг
        haxGetFastItem       = { "haxGetFastItem", "c", "ipp>v" },       -- #79: (слот, &SID, &число) — панель 1…9
        asidSet              = { "asidSet", "c", "ii>v" },               -- #87: (слот 1..9, SID) — поставить на панель (0 — убрать)
        asidSetActive        = { "asidSetActive", "c", "ii>v" },         -- #88
        -- вкладка «Параметры»: 29 строк (hpGetCount); вид строки — 4-й аргумент: 0 число (уровень, опыт, деньги),
        -- 1 отношение от центра √|v|·10.15 px (±100), 2 полоса √v·20.3 из 203 px (навыки, зависимости: 0..100),
        -- 3 галочка Да/Нет; группы разделены после строк 2, 12, 19, 22 групп
        hpGetCount           = { "hpGetCount", "c", ">i" },              -- #69
        hpGetParamInfo       = { "hpGetParamInfo", "c", "ippp>v" },      -- #70: (номер, имя cp1251, &float, &int вид)
        -- блокнот: кольцо 0x2000 записей по 8 байт {char* текст, i16 SID персонажа}, последняя — logGetLastMsgID
        logGetPointer        = { "logGetPointer", "c", ">p" },           -- #61
        logGetLastMsgID      = { "logGetLastMsgID", "c", ">i" },         -- #62
        -- миссии: 0x80 записей по 0x41D0: +0 занята, +4 номер, +8 подзадач, +0xC флаги (0x2 — удалена),
        -- подзадачи с +0x10 по 0x41C; активная — (номер, подзадача)
        missionGetPointer    = { "missionGetPointer", "c", ">p" },       -- #66
        missionGetActive     = { "missionGetActive", "c", "pp>v" },      -- #68: (&номер, &подзадача)
        missionSetActive     = { "missionSetActive", "c", "ii>v" },      -- #67
        -- торговля (Xenus ConfirmBuy, +0x51EB0): цена за штуку у владельца (0 — не продаётся/не покупается), деньги
        gameGetPrice         = { "gameGetPrice", "c", "ii>f" },          -- (владелец, SID) -> цена за штуку
        gameChangeAmountOfMoney = { "gameChangeAmountOfMoney", "c", "ifif>v" }, -- #72: (кто, Δ, второй, Δ)
        -- улучшения оружия: уровень на экземпляре (макс. по параметрам "#…" копии SID; 0 — не улучшено). Родное окно
        -- красит ячейку: 1–2 — синим (0xFFBFBFFF), 3–4 — оранжевым (0xFFFFBF00). Навык улучшения — gameGetUpgradeSkill:
        -- (0 или 0x20 — сам Сол) [игрок+0x1A220]·0.01, мастер — 1.0. Удача своими руками: s²·0.00006 + 0.51875 (s 0..100)
        upgradeGetLevel      = { "upgradeGetLevel", "c", "i>c" },        -- #84: (SID) -> уровень (байт)
        gameGetUpgradeSkill  = { "gameGetUpgradeSkill", "c", "i>f" },    -- #76: (0/0x20 — сам, иначе мастер)
        upgradeGetParameterLevel = { "upgradeGetParameterLevel", "c", "ii>c" }, -- #85: (SID, номер параметра) -> уровень
        gameGetUpgradePrice  = { "gameGetUpgradePrice", "c", "iip>f" },  -- #75: (кто 0x20/мастер, SID оружия, &наборы[5])
        upgradeGetSidDescStr = { "upgradeGetSidDescStr", "c", "ip>v" },  -- #86: (SID, буфер) — строка описания предмета
    },
}

-- t_entity (vital.dll): общие поля всех сущностей мира (sv_ent[4096])
K.entity = {
    vtable    = 0x00,   -- ptr
    type      = 0x08,   -- u32 FourCC ('play', 'ecar', 'enpc'...)
    id        = 0x14,   -- i16 индекс в sv_ent
    smid      = 0x16,   -- i16
    init_pid  = 0x18,   -- i16 PID из уровня
    linkto    = 0x1C,   -- i32 linkto_pid
    origin    = 0x20,   -- 3 × f32 позиция в мире
    angles    = 0x2C,   -- 3 × f32
    flags     = 0x38,   -- u32 (0x100000 = юнит, см. game.dll!IsUnitInClass)
    layer     = 0x48,   -- u32 'Layer Flags'
    state     = 0x938,  -- i32 у юнитов, 10 = уничтожен/мёртв
    side      = 0xAFC,  -- u8 у юнитов (флаг 0x100000): фракция, см. K.sides (game.dll!GetUnitSide)
    sid       = 0x8EC,  -- u16 у юнитов: SID (имя — vital.dll!sidGetName, опыт — hpObjectDestroyed)
    last_hit  = 0xB00,  -- u8 у юнитов: сторона того, кто последним ранил (9 = игрок); пишет t_npc::shot
    hit_by    = 0xAFE,  -- i16 у юнитов: индекс того, кто последним ранил
    hit_weapon = 0xB01, -- u8 у юнитов: тип оружия последнего попадания (t_*::shot: 1-й аргумент & 0x1F -> таблица 0x627EF1B2)
    location  = 0xB0C,  -- i16 у юнитов: локация карты (mapFetchLocation), где он «прописан»
    rigid     = 0x928,  -- ptr твёрдого тела у юнитов; позиция тела — 3 × f32 по +0xFC (t_walkunit::svGetOutCar)
    rigid_flags = 0x8,  -- u32 у твёрдого тела (+0x928): биты in_car_bits — пеший сидит в технике
    rigid_vel = 0x118,  -- 3 × f32 скорость твёрдого тела пешего (t_player::svGetInCar 0x6206C742 обнуляет; как у машин)
    in_car_flags = 0x108, -- t_player::svGetInCar: (+0x928)+8 |= 0x108
    in_car_bits = 0x8,  -- svGetInCar ставит 0x108, svGetOutCar снимает; 0x100 есть и у пеших (флаги пешего 0x24B01,
                        -- водителя 0x24B09) — признак «в технике» только 0x8
    car_id    = 0x101CE,-- i16 у пеших: номер техники, в которую сел (svGetInCar)
    model     = 0xAD8,  -- u16 у юнитов: номер модели (sidGetModelID); у прохожих решает «драться или прятаться»
    talk_time = 0x10290,  -- f32 у t_npc: когда начат разговор с игроком (состояние 17, сообщение 0x8075); через 15 с выходит
    program   = 0xACC,  -- список команд ИИ (t_walkunit::prgClear очищает); прохожий не планирует, пока он не пуст
    alert     = 0x6488, -- u8 у пеших (t_walkunit): 0 спокоен, 2 тревога/бой (IsInPeace, ParseSound, shot)
    enemies   = 0x94C,  -- таблица врагов юнита (SetEnemyInfoLo), записи по 0x4C: +0 id врага, +0x10 точка
    enemy_count = 0xAC8,-- i32 число записей в таблице врагов (не больше 4)
    enemy_size = 0x4C,  -- запись врага (SetEnemyInfoLo 0x62092E60): +0 id, +4 u16 флаги, +0xC (+0x93C врага),
                        -- +0x10 3×f32 где враг (последнее известное), +0x1C 3×f32, +0x2C f32 когда (таймер игры),
                        -- +0x30 3×f32 прошлая точка, +0x3C прошлое время
    enemy_pos  = 0x10,
    enemy_time = 0x2C,
    view_cos  = 0x940,  -- f32 у пеших: cos половины поля зрения дальнего взгляда (IsEnemyVisibleIn; ближе 10 м — ±96°)
    view_range = 0x1021C,-- f32 дальность зрения (× освещённость/множитель цели × глобальный 0x62116CDC)
    view_min  = 0xAEC,  -- f32 нижняя граница дальности
    size      = 0x1F4,  -- f32 размер юнита (человек 100): зрение врага × ((размер − 25)/90 + 0.07); присел — меньше
    weapon_kind = 0x100E4,-- u8 у бойцов: вид оружия в руках (9 нет, 12/13 холодное, 29 копьё, прочее — огнестрел)
    weapon_obj = 0x10178, -- t_virtualweapon оружия юнита (svReload, InitDispersion)
    mag_ammo  = 0x10180,  -- i32 патронов в магазине; +0x1017C — ёмкость
    mag_size  = 0x1017C,
    dispersion = 0x10194, -- f32 разброс стрельбы NPC (SetDispersions)
    melee     = 0x1022C,  -- i32 драться врукопашную
    attack_replan = 0x10254,-- f32 когда перестроить атаку (FireFrame)
    search_start = 0x10264, -- f32 начало поиска (13); через 60 с — назад в исходное состояние
    init_state = 0xAF8,   -- i32 исходное состояние (куда вернуться после поиска)
    prev_state = 0x1028C,-- i32 у t_npc: куда вернуться из испуга (StateAfraid с пустой программой)
    body_hp   = 0x10104,-- 6 × f32 здоровье частей тела (ноги, руки, торс, голова) — как у игрока (t_walkunit; у NPC
                        -- проверяется bp.fighters: годно, если числа в 0..10)
    patrol_smid = 0x10280, -- i32 у t_npc: меш, по меткам которого ходит патрульный (из "Partol Marks")
    patrol_mark = 0x10288, -- i32 текущая метка (+0x10284 — предыдущая); у меток +0x2C соседи, +0x4C их число
    nav_node  = 0x93C,  -- u16 у пеших: узел навигационной сетки меша, на котором стоит (aiAStarSearch)
    nav_mesh  = 0x93E,  -- u16 у пеших: этот меш (smid)
    hostage_follow = 0x102A4, -- i32 у t_npc: заложник идёт за игроком (StateHostage без него стоит на месте)
    hostage_goal   = 0x10298, -- 3 × f32: точка игрока, к которой заложник строит путь (пересчёт, если игрок ушёл)
}

-- «Разрешение» локации (game.dll!mapSetLocationAuthorize(фракция, сторона, локация, уровень)): отношение
-- фракции в этой локации к стороне (игрок — 9) поверх общего ранга. 3 — враг (игра пишет сообщение),
-- 2 — настороже. Так игра делает NPC враждебными, если игрок стрелял рядом или ранил их (t_npc::ParseSound,
-- t_npc::shot, t_car::shot), даже когда фракция к нему дружелюбна.
-- Менеджер прохожих (game.dll, база 0x62000000 без ASLR): список PID созданных прохожих struct_list* по
-- 0x627F57EC. Спавнер считает их (параметр 12 менеджера 10 — максимум) и сам удаляет ушедших далеко:
-- List_DelByData(&список, pid) + EN_RemoveFromScene. Реакция прохожего на угрозу (t_npc::SignalPasserBy)
-- зависит от модели +0xAD8: 0x0F/0x38/0x39/0x3D — бой (состояние 12), 0x14/0x15/0x1E — 34, прочие — прятаться (35).
K.passers = { list = 0x627F57EC, game_base = 0x62000000, fight_models = { [0x0F] = true, [0x38] = true, [0x39] = true, [0x3D] = true } }
-- Городской спавнер прохожих 0x620BE210 (bp.passers): максимум — i32 [max] (менеджер 10, параметр 12; параметр 1 —
-- включены ли, [0x624C3C94]; чтение 0x620BE140, значения — resource.qrc, ресурс вида 21), раз в 0.5 с.
-- Инструкции, которые меняет bp.passers.tune (своими константами): радиус попытки k = from + step·k (double,
-- fmul [step] / fadd [from]), удаление dist² > (база + добавка·cos)² (float, fmul / fadd), «с попытки 4 — в любом
-- направлении» (cmp [esp+0x28], 4). Порог «за плечом» — cos < 0.3 (fcomp qword 0x620F7980, общая константа).
K.passers.max = 0x627F57F8
K.passers.spawn_step_at, K.passers.spawn_from_at = 0x620BE5C3, 0x620BE5C9
K.passers.despawn_front_at, K.passers.despawn_at = 0x620BE434, 0x620BE43A
K.passers.any_dir_at = 0x620BE896
K.passers.code = {    -- исходные байты (проверка сборки): string.char
    { at = 0x620BE5C3, orig = string.char(0xDC, 0x0D, 0x60, 0x80, 0x0F, 0x62) },
    { at = 0x620BE5C9, orig = string.char(0xDC, 0x05, 0x98, 0x7B, 0x0F, 0x62) },
    { at = 0x620BE434, orig = string.char(0xD8, 0x0D, 0xC0, 0x80, 0x0F, 0x62) },
    { at = 0x620BE43A, orig = string.char(0xD8, 0x05, 0xC0, 0x81, 0x0F, 0x62) },
    { at = 0x620BE896, orig = string.char(0x83, 0x7C, 0x24, 0x28, 0x04) },
}

-- Команды движения MakeGoProgram(точка, путь, 0, узлов, ноги, 0x101, торс, 0): ноги 0x201 шаг, 0x202 бег;
-- торс 0x200 обычный, 0x201 — боевая стойка (так бегут бойцы, t_mhitman::CheckProximity / ScriptAddCmd в тревоге)
K.move = { walk = 0x201, run = 0x202, torso_calm = 0x200, torso_ready = 0x201 }

K.authorize = { alert = 2, hostile = 3 }   -- mapGetLocationAuthorize(фракция, сторона, локация): t_location+0x1C+(ф*16+с)*4
-- Множитель зрения всех юнитов по времени суток (gtimeGet): 1.0 днём, 0.8 утром/вечером, 0.5 ночью
K.view_daylight = 0x116CDC    -- f32, game.dll + это
K.difficulty = 0x11F6F8       -- u8, game.dll + это: сложность (точность NPC — SetDispersions)

-- Авторынок (внутренняя функция game.dll +0xACAC0, хук ядра "dealer_scan"): торговец покупает ближайшую
-- к игроку машину 'ecar' с флагом 0x40, не занятую миссией, в радиусе sqrt(25e6) = 5000 единиц (≈50 м).
-- Действие диалога «продать» удаляет её (EN_Delete) и зовёт VehicleStackSold.
K.dealer = {
    radius = 5000,
}

-- t_car (game.dll): машина, тип 'ecar'
K.car = {
    unit_flags = 0x930,  -- u32 флаги юнита: 0x40 — машину можно брать игроку, 0x80 — повреждена/брошена
    side       = 0xB00,  -- u8 кто нанёс последний урон (9 = игрок)
    mission    = 0xB0E,  -- i16 номер миссии, к которой привязана машина (0 — нет)
    key_sid    = 0xB40,  -- i16 'Key SID': предмет-ключ, без него в машину не сесть (0 — ключ не нужен)
    driver     = 0xC60,  -- i16 индекс водителя в sv_ent
    door_state = 0xC78,  -- u32 флаги машины; 0x800000/0x1000000 ставит svUpdateDoorFlags по таймеру дверей 0/1
                         -- (смысл «анимация двери идёт/закончилась» не проверен), 0x2000000 снимается при посадке
    init_wppid = 0xFB4,  -- i32 'Init WpPID'
    door_time  = 0x10E4, -- 2 × f32 время начала анимации дверей (svPlayDoorAnime)
    controls   = 0xB50,  -- 0x44 dword управления ИИ (газ +0xB50, руль +0xB54, флаги +0xB58: 8 — ручник)
    alarm      = 0x10C8, -- i32: 1 — тревога (в машину стреляли): в патруле едет быстрее и петляет
    rigid      = 0x928,  -- ptr твёрдого тела; скорость — 3 × f32 по +0x1BC, позиция — по +0xFC
    -- состояние (t_car::shot / Explode, 2026-10-18): прочность 0..1 (≤ 0 — горит, −1 — взорвана), пожар — бит
    -- burning_bit в door_state и время начала fire_time (DrawFrameTime; новое попадание по горящей отнимает
    -- [0x620F7918] — взрыв раньше), уничтожена — state == dead
    durability = 0x934,  -- f32
    burning_bit = 0x4000,
    fire_time  = 0x10B8, -- f32
    state      = 0x938,  -- i32: 0 ручное, 1 патруль, 0x24, 0x2D, 10 — уничтожена
    dead       = 10,
    -- колёса: бит wheel_bit << (n − 1) в door_state — колесо n (1..4) пробито. Ставит t_car::shot по части тела n
    -- (6-й аргумент 1..4, 0x62031AC1) и зовёт vfunc wheel_vfunc (физика прокола), снимает флаг тела +8 & 0x200;
    -- у машины игрока (clGetFocus(4) == номер) с шансом frand прокол отменяется. Клиент сети (t_car::readmsg) по
    -- изменившимся битам рисует «wheel_explosive» и звук. Поле 6 сетевой таблицы машины = door_state.
    wheel_bit  = 0x10000,
    wheel_vfunc = 0x130,
}

-- Миникарта (bp.minimap): процедурная текстура "MAP" 512×512 (XenusTextures.dlv 0x5000A3C0), 0.00255 px на ед.,
-- север вверх; якорь последней перерисовки — f32 XenusTextures+anchor_x / +anchor_z.
K.minimap = { material = "MAP", size = 512, scale = 0.00255, anchor_x = 0x10B3C00, anchor_z = 0x10B3C08, anchor_sane = 30000,
              -- жёлтая стрелка игрока, которую игра рисует в текстуре: ищем её (bp.texture.find_color) около середины
              arrow_color = { 255, 255, 0 }, arrow_tol = 80, arrow_min_px = 4, find_radius = 64, find_every = 0.25,
              -- спрайт стрелки 9×9 (ARGB, 0xFF000000 — прозрачно) — XenusTextures 0x50031048; читают миникарта
              -- (mov eax, [edx*4+таблица] по +arrow_read) и большая карта (0x50008EAA)
              arrow_read = 0xB9E7, arrow_table = 0x31048, marker_color = { 255, 0, 254 } }

-- Такси (bp.taxi): точки — game.dll mapGetTaxiPoints(SMID[], &число) (копия массива 0x622927C8, число [0x627F578C]),
-- цена — taxiGetPriceToSMID(SMID). Окно такси: обработчик Xenus+0x57083 ставит байт K.hud.taxi_flag и открывает
-- HUD_ShowInventory(5, 0); выбор точки — [0x5B58C49C] = SMID; закрытие окна (Xenus+0x4E5B3) при байте шлёт
-- msgSendOutside(3, 0x808B, SMID или 0, 0) и снимает байт, затем 0x8014(1).
K.taxi = { msg_choice = 0x808B, msg_closed = 0x8014, max_points = 256, cell = 20000, origin = 10000, selected = 0x258C49C }

-- Техника под управлением игрока (bp.vehicle): фокус управления — vital clGetFocus(focus) (Сол или его техника).
-- Прочность f32 +0x934 (0..1; брошенная машина получает 0.5..1), топливо f32 +0xB10 из +0xB14 (у брошенной — 3 % и
-- немного сверху), машина с оружием — u8 +0x10DD ≠ 0. Выбранный слот оружия (SelectWeapon, i8): вертолёт +0x104D8,
-- самолёт +0x104B0, катер +0x104C4. Оружие — game.dll haxGetFastItem(слот, &SID, &число) -> GetFastItem техники.
-- Интерфейсу game.dll шлёт: 0x8004 {прочность} + вид (1 машина, 2 вертолёт/самолёт/катер, 3 машина с оружием),
-- 0x80D8 {топливо, доля; −1 — пешком}, 0x800C — патроны оружия техники (hud.ammo()), 0x8009 — вид прицела.
K.vehicle = {
    focus = 4, health = 0x934, fuel = 0xB10, fuel_max = 0xB14, car_weapon = 0x10DD, slots = 12,
    selected = { heli = 0x104D8, plane = 0x104B0, boat = 0x104C4 },
    msg_health = 0x8004, msg_fuel = 0x80D8, msg_ammo = 0x800C,
}
-- Операции над техникой (Сол смотрит на машину: «Операция над техникой»): game.dll 0x620CD400 заполняет слоты с
-- 0x627F47B8 (по 0xC: +4 u16 SID значка) и шлёт msgSendOutside(3, 0x8074, слоты, 1) — та же панель слотов (бит
-- 0x200000), что у «кто идёт?» и быстрого обыска; машина — i32 [ops_target] (0 — панели нет). Клавиши действий
-- 0x93… (F1, F2 …) -> 0x620CD1C0(слот, машина): слот 1 — сесть за руль; значок = managerGetParamValueInt(1, N):
-- 3 колесо (0x80D7 машине), 4 багажник (msgShowInventory(7, машина)), 5 толкнуть (0x80FA), 6 ехать, 10 канистра (0x8101).
K.vehicle_ops = {
    target = 0x627F58CC, slots = 0x627F47B8, slot_size = 0xC, slot_sid = 4, max = 12,
    icons = { [3] = "wheel", [4] = "trunk", [5] = "push", [6] = "drive", [10] = "fuel" },   -- manager 1, параметр -> вид
}

K.world_unit = K.world_unit or 100    -- единиц мира в метре

-- Состояния ИИ машины (+0x938, t_car::AutomatFrame): 1 патруль (едет по маршруту), 0x24 едет к точке,
-- 0x2D «остановиться и выйти» (тормозит; при скорости < 10 водитель выходит командой 7), 0 ручное, 10 уничтожена.
K.car_state = { manual = 0, patrol = 1, move_to = 0x24, stop_and_go_out = 0x2D, dead = 10 }

-- Смещения в таблице виртуальных методов юнитов (общие для t_unit и потомков; проверено по vtable t_car)
-- Записи SID (vital.dll): таблица указателей [SID] (до max), адрес — в коде sidGetName (+code_off, после 8B 04 85).
-- Запись 0x24 байта (sidCreate): +0 класс (i16), +2 SID шаблона (i16; 0 — сама шаблон; у экземпляров строки
-- берутся из шаблона), +4 малая модель (char*), +8 модель (char*), +0xC имя (char*, cp1251), +0x10 параметры (nvt).
-- sidCreate(шаблон) ищет свободный слот сверху вниз (с 0x1FFF), sidDelete освобождает только экземпляры.
-- clone_mark/clone_magic — метка клонов bp.sid.clone (за концом записи).
-- Башня техники (game.dll): текущие углы (3 × f32, радианы: наклон, поворот, крен) на серверном объекте — их
-- UpdateNetTable несёт в сетевую таблицу, по ним клиентская копия рисует модель (GetAnimParams). Водитель задаёт
-- прицел в своей клиентской копии (clRcvMsg), StateManual переносит его в серверный объект: ЗРК cl+0xEA0 -> sv+0xE94,
-- Вулкан cl+0xCE0 -> sv+0xCD4 (наклон -20°…60°), танк cl+0xF5C -> цель sv+0xFB0, текущий sv+0xF5C поворачивается к ней.
-- Машина с пулемётом: сетевая переменная 2 — +0x1094 (t_car::UpdateNetTable 0x6202DE6C). У вертолёта, самолёта,
-- катера башни в сетевой таблице нет. GetDemoAngle/SetDemoAngle (vtable +0x6C/+0x70) — то же поле у танка, у
-- машины и ЗРК — прицел (+0x10A0, +0xEA0), у Вулкана — пустой метод t_entity.
K.turret = { ecar = 0x1094, etnk = 0xF5C, ntnk = 0xF5C, esam = 0xE94, evul = 0xCD4 }

-- Анимация техники (game.dll, UpdateNetTable классов): клиентская копия рисует винты, газ, звук двигателя по сетевым
-- переменным, которые серверный объект считает из своих полей. +0xB30 — двигатель работает (ставит svRcvMsg при
-- посадке водителя, патруль; бит 0 переменной 2); вертолёт (0x6203F320): +0x1045C обороты винта (перем. 5),
-- +0x10440 (4), +0x104CC (3); самолёт (0x6205E450): +0x1042C (3), +0x10430 (4); катер (0x620849D0): +0x104B4 газ (3),
-- +0x104B8 (4), а без водителя глушит двигатель (+0xB30 = 0) по таймеру +0x10548 (обнулять — таймер заново).
-- До 4 полей на класс, значения — сырые 4 байта (мультиплеер передаёт их в VSYNC).
K.vehicle_anim = {
    ehel = { 0xB30, 0x1045C, 0x10440, 0x104CC },
    epln = { 0xB30, 0x1042C, 0x10430 },
    eshp = { 0xB30, 0x104B4, 0x104B8 },
    etnk = { 0xB30 }, ntnk = { 0xB30 }, esam = { 0xB30 }, evul = { 0xB30 },
}
K.ship_engine_timer = 0x10548

K.sid = { code_off = 0x19, max = 0x2000, rec_size = 0x24, class = 0, parent = 2, small_model = 4, model = 8, name = 0xC,
          params = 0x10, clone_mark = 0x24, clone_magic = 0x4C504221 }

-- Рендер (verender2.dll, база 0x69000000), разведка для рагдолла — см. docs/reverse-notes.md «Анимация персонажей»
K.render = {
    entity_draw = 0x6904F3D0,      -- отрисовка сущности: clGetEntityAnimParams -> model_draw
    model_draw  = 0x69019CC0,      -- (объект, id, модель, матрица, tMorphParams*, флаг): части модели (+0x68/+0x6C)
    part_skinned = 0x6901D530, part_static = 0x6901CF10,   -- метод части vtable +0xC, 12 аргументов
    pose        = 0x69042500,      -- поза скелета из слоёв анимации
    quat_decode = 0x6903B340,      -- сжатый кватернион (3×short) -> float[4]
    half_decode = 0x6903B230,      -- half float ×3
    slerp       = 0x6900C450,
    cb_entity_light = 16,          -- VE_SetCallBack: f(word модель, int id, буфер) -> bool, свой свет сущности
    morph_size  = 0x1C,            -- tMorphParams: запись на часть/слой
    -- углы записей tMorphParams (+0x10/+0x14/+0x18, радианы): какие кости поворачивают (проверено на прохожем)
    morph_angles = 0x10, morph_bone = { root = 0, spine = 1, neck = 2, head = 12 },
    -- DX8RENDER.DLL (база 0x61000000): загрузка палитры костей в шейдер; массив матриц всех костей модели
    palette_upload = 0x6103B320,   -- eax, ecx; стек: число, BYTE номера[], float матрицы[кость][12]; ret 0xC
    palette_first_reg = 12, bone_matrix_floats = 12,
    -- свет моделей (сетка освещения уровня, LV2 0x60): LEVGetLightAtPoint(float* pos, u16 уровень, u32* окружение,
    -- u32* свет, float* dir) -> bool, cdecl (sub_69054FF0, a6 = 0: день·DayMod + ночь·NightMod, как Render_EnableLight);
    -- уровни: таблица levels[u16] -> объект, +0xC -> +0x161B0 -> сетка (+0 x0, +4 z0, +8 nx, +0xA nz, +0xC ymin,
    -- +0x10 yrange, +0x14 шаг, +0x18 записи); mods/singleplayer/lightprobe
    -- сетки — в координатах клетки, номер уровня = SMID; мир -> клетка: LEVGlobalToLocal(float* pos на месте,
    -- u16* SMID) -> bool, cdecl
    light_at = 0x690393A0, levels = 0x691F1748, level_grid = 0x161B0, global_to_local = 0x69039260,
    -- в конце выборки свет += окружение·k, окружение ·= 1 − k (sub_69055A10); k — GAME.INI [Game]
    -- DYNAMICCONTRAST (VE_LaunchEngine), без ключа 0.2
    light_sample = 0x69054FF0, light_transfer = 0x69055A10, dynamic_contrast = 0x690731AC,
    -- фары/блики: POINTLIGHT разбор 0x6901E6C0, FLARE 0x6901EEA0, TFlareModel::Render 0x6901F2E0, видимые 0x691F1720
    pointlight_parse = 0x6901E6C0, flare_parse = 0x6901EEA0, flare_render = 0x6901F2E0,
}

K.vt = {
    use_command      = 0x100,  -- UseCommand(short seat, short user, ushort cmd, uchar)
    set_enemy_info   = 0x9C,   -- SetEnemyInfo(int id врага, float* позиция) — юнит узнаёт о враге
    set_snd_enemy    = 0xA0,   -- SetSndEnemyInfo: враг по звуку (без точного места)
    trace_light      = 0xB0,   -- TraceLight(float* точка, float*, short*, int) — освещённость
    parse_sound      = 0xEC,   -- ParseSound(short id источника, int вид): 1 шум/шаги, 2 выстрел, 6 взрыв
    add_sound        = 0xF0,   -- svAddSound(u32 звук, short id источника, int вид) — юнит слышит звук
    shout            = 0x114,  -- shout(char* фраза, int, float)
    enemy_visible    = 0x158,  -- IsEnemyVisibleIn(int id, float* точка, float размер цели) -> 1 видно, 2 нет
    listen           = 0x160,  -- Listen(): поза «прислушаться» (команда 0x205)
    automat_setstate = 0xC8,   -- AutomatSetState(int состояние)
    automat_signal   = 0xCC,   -- AutomatSignal(int сигнал, void*) — 4: «в меня стреляли» (параметр — точка)
}
K.signal = { shot = 4 }

-- Фракции (стороны) и отношения игрока к ним. game.dll: sideGetRank/sideSetRank/sideAddRank(side, float),
-- таблица t_teamside[16] по 0x290 байт, ранг — f32 по адресу 0x624C851C + side*0x290, диапазон -1..1.
-- Игра показывает ранг ×100 (отладочный вывод SIDE_OFFICIALS=%.0f…), поэтому «единица» отношения = 0.01.
-- Сама игра: убийство человека -0.03, машины/ПВО -0.05, вертолёта/катера/танка -0.1 (MakeAllDeadActions).
-- sideAddRank делит изменение пополам, если оно того же знака, что и текущий ранг (+ к + или − к −),
-- и шлёт интерфейсу сообщение 3/0x8080 (значок «отношения изменились»).
K.sides = {
    [1] = { id = "officials", ru = "Официалы",       en = "Officials" },
    [2] = { id = "guerrilla", ru = "Партизаны",      en = "Guerrillas" },
    [3] = { id = "narco",     ru = "Наркомафия",     en = "Narco mafia" },
    [4] = { id = "bandits",   ru = "Бандиты",        en = "Bandits" },
    [5] = { id = "indians",   ru = "Индейцы",        en = "Indians" },
    [6] = { id = "cia",       ru = "ЦРУ",            en = "CIA" },
    [7] = { id = "civilians", ru = "Мирные жители",  en = "Civilians" },
    [8] = { id = "police",    ru = "Полиция",        en = "Police", custom = true },  -- нет в игре: номер свободен,
                                                     -- мод police делает его фракцией полиции
    [12] = { id = "grudge",   ru = "Обиженные",      en = "Grudge", custom = true },  -- bp.side.grudge
}
-- Таблица фракций t_teamside[16] (по 0x290): +0 враги (16 × i32 сторон), +0x40 их число, +0x44 ранг к игроку
-- (f32), друзья — по -0x44 (число по -4). sideUpdatePlayer: ранг < 0 — игрок (9) в списке врагов фракции, иначе
-- в списке друзей. Боевой ИИ (t_mhitman::CheckProximity, ParseSound) решает «враг» по sideIsEnemyTo.
K.teamside = { base = 0x624C84D8, size = 0x290, enemies = 0x0, enemy_count = 0x40, rank = 0x44 }
K.side_player = 9      -- GetUnitSide(игрок)
K.side_grudge = 12     -- «личная обида» (bp.side.grudge): номер в игре свободен, ранг −1 — враг игроку
K.side_count  = 16
K.rank_unit   = 0.01   -- одна «единица» отношения

-- Значок фракции на экране (слева: портрет, имя, полоса отношений; Xenus+0x1C0F0, хук ядра hud.set_faction_signal).
-- game.dll каждый кадр (0x620CE320) ищет самое важное событие фракций 1..15: у каждой таймеры f32 (активно, пока
-- больше DrawFrameTime) по timers + сторона*stride + 4*уровень:
--   1 — NPC фракции видит Сола во враждебной локации, 2 — враг видит Сола без тревоги (сейчас спросит «кто идёт?»),
--   3 — враг в бою с Солом (t_mhitman::UpdateEnemyInfo), 7 — отношение изменилось (sideAddRank, 3 с; +0x28 время
--   начала, +0x2C знак i8) — и шлёт msgSendOutside(3, 0x807D, сторона−1, уровень): Xenus+0x5682C кладёт их в
--   [side] (с нуля) и [level]; у мирных (7) остаётся только уровень 7, у остальных — < 8.
-- 0x8080(сторона, знак): Xenus пишет знак в байт [rel_sign + сторона] (стрелки вкладки «Параметры»), через 3 с — 0.
-- Атлас hud\signal_g.tga 512×512: фракции 1..6 по столбцам 74 px, строки фона по 105 px (0 серый, 1 зелёный,
-- 2 жёлтый, 3 красный); в ячейке портрет 74×74, ниже имя и полоса. Уровень -> строка: 1 — 0, 2/4 — 2 (мигает, «?»),
-- 3 — 2 («!»), 5 — 1 (мигает), 6 — 3 (мигает); 7 — панель изменений отношений (Xenus+0x1BA10).
K.faction_signal = {
    draw_fn = 0x1C0F0, side = 0x259427C, level = 0x2594280, rel_sign = 0x2594287,   -- Xenus.exe + смещение
    rel_sides = 7,        -- знаки есть только у фракций 1..7: с [rel_sign + 9] = 0x5B594290 начинается сдвиг карты
    timers = 0x627F4B90, stride = 0x30, change_level = 7,                            -- game.dll (абсолютные)
    atlas = "hud\\signal_g.tga", atlas_size = 512, cell_w = 74, cell_h = 105, face = 74, faces = 6,
    rows = { [1] = 0, [2] = 2, [3] = 2, [4] = 2, [5] = 1, [6] = 3 },
}
-- «Кто идёт?» — враждебный NPC спрашивает Сола (game.dll au*: auCreate(npc, сторона, локация, задержка),
-- auNewFrame, auSelect(вариант), auCancel; адреса абсолютные). Если отношение фракции ≥ 0.2 (sideRankCode ≥ 2),
-- игра отвечает сама («свой», тип 3). Иначе — вопрос: [open] = 1 (auIsOpened), [npc] u16 — кто спросил,
-- [state] u16 = 9 — спрашивают Сола; варианты: число [count], тип [types + 4i], текст [texts + 4i]
-- (vital!resGetString(номер, текст, звук)), значок — SID u16 [slots + 0xC*i + 4] (managerGetParamValueInt).
-- Типы: 2 — «Не стреляй, я свой!» (ложь; пропустят с шансом 35 %), 4 — взятка (есть, если Сол ближе 3 м и денег
-- больше 500; пропустят), 3 — правда «свой». Ответ — клавиши действий 0x93.. (F1, F2 …) -> auSelect(0, 1 …);
-- действие 0x71 — auCancel (молчать = враг). Варианты игра шлёт msgSendOutside(3, 0x8074, слоты, 1): Xenus
-- кладёт их в панель слотов (бит маски 0x200000, объекты K.hud.slot_panel_objects) — другой работы у неё нет.
K.challenge = {
    open = 0x627F5678, npc = 0x6211F8AC, state = 0x6211F8A8, count = 0x6211F850,
    types = 0x6211F780, texts = 0x6211F868, slots = 0x6211F7C0, slot_size = 0xC, slot_sid = 4,
    asked_player = 9, msg = 0x8074, lie_chance = 0.35,
    kinds = { [2] = "lie", [3] = "friend", [4] = "bribe", [1] = "silent" },
}

K.player = {
    state    = 0x938,
    body     = 0x10104,
    money    = 0x1014C,
    hp_total = 0x1A094,
    exp      = 0x1A208,
    weapon_obj  = 0x1A098,   -- ptr: объект оружия в руках (t_player::SelectWeapon зовёт его vtable+0x9C/+0xA0)
    weapon_item = 0x1A134,   -- i32: SID оружия в руках (пишет t_player::SelectWeapon, передаёт gamecodeUseItem)
}

-- Родной HUD (Xenus.exe, база 0x59000000 без ASLR). Маска HUD_SetElements (hud.mask()):
--   элементы игрового экрана 0x4, 0x10, 0x40, 0x100, 0x2000 (миникарта), 0x10000, 0x200000; прочие биты — окна.
-- Компас и миникарта рисуются каждый кадр функциями без объектов HUD (хуки ядра: hud.set_compass/set_minimap).
K.hud = {
    bit_minimap   = 0x2000,
    compass_fn    = 0x31410,    -- Xenus+: void(), молчит при битах 0x2000 | 0x89
    minimap_fn    = 0x47C80,    -- Xenus+: void(), квадрат 255x255, центр (ширина − 134.5, 132)
    minimap_msg   = 0x806F,     -- msgSendOutside(3, 0x806F, вкл, 0): обработчик Xenus+0x56608 ставит/снимает 0x2000
    minimap_state = 0x7F5650,   -- game.dll+: int 0/1, переключает действие клавиш 0x72 «Mini Map/Net Players» (Tab)
    key_minimap   = 0x72,       -- kmGetKeyState(0x72, …)
    compass_center = { -45, 45 }, compass_radius = 30,   -- от правого края экрана
    minimap_frame = 0x716,      -- объект HUD (Quads): рамка и полоса масштаба миникарты, его ставит Minimap_Draw
    -- патроны: msgSendOutside(3, 0x800C, {1, u8, i32}) -> Xenus [0x59DE37C8] u8 и [0x59DE37CC] i32 (hud.ammo())
    ammo_msg = 0x800C, ammo_clip = 0xDE37C8, ammo_rest = 0xDE37CC,
    ammo_objects = { 7, 9, 0xA, 0x861, 0x6A9, 0x771, 0x8B0 },   -- элемент патронов «%d/%d» (бит 0x10)
    -- панель оружия (бит 0x200000): 12 слотов, объекты 0x868+i (текст), 0x874+i, 0x880+i (модель-иконка), 0x88C+i,
    -- 0x898+i, 0x8A4+i; плюс 0x661, 0x857, 0x858. Слоты — массив Xenus 0x5B5645E8 (шаг 0xC: номер, число, SID).
    weapon_slots_objects = { 0x661, 0x857, 0x858 },
    -- прицел: элемент маски 0x40 (обычный прицел; объекты 0, 0x2F, 0x32A, 0x770), 0x80 — оптика/бинокль (рисует
    -- Xenus+0xA3F0 каждый кадр). Структура Crosshairs в Xenus 0x5B56111C: +0 включён, +1 блок, +4 тип прицела
    -- оружия, +0xC разброс f32 (размер прицела = разброс × 5, если тип ≠ 0), +0x14 вид оптики (0..6). Игра шлёт
    -- msgSendOutside(3, 0x8006, тип, разброс, вид) -> Crosshairs::Set (Xenus+0xA360); Enable/Disable — +0xA2D0/+0xA2E0.
    crosshair = { struct = 0x256111C, kind = 4, spread = 0xC, scope = 0x14, spread_scale = 5, bit = 0x40, scope_bit = 0x80,
                  objects = { 0, 0x2F, 0x32A, 0x770 }, msg = 0x8006 },
    -- подпись под прицелом — на кого он наведён (фракция NPC красным/зелёным по отношению, «Такси» и т. п.): game.dll шлёт
    -- msgSendOutside(3, 0x8068, {f32 x, f32 y, …, +0xC текст[0x100] cp1251, +0x10C цвет ARGB}) -> Xenus+0x563A9 кладёт
    -- текст в [aim_text], цвет в [aim_color]; Xenus+0x29FE0 каждый кадр ставит объект 0x32A (HUD_AddObject_Text) и
    -- байт [aim_shown] = 1, +0x17070 убирает объекты прицела и снимает байт (bp.player.aim_label())
    aim_text = 0xDE37F8, aim_color = 0xDE38F8, aim_shown = 0xDE38FC, aim_object = 0x32A, aim_msg = 0x8068,
    -- панель оружия 1–9 / «Убрать оружие» (видна, когда меняешь оружие): элемент маски 0x4 — строит Xenus+0x18550,
    -- убирает +0x18BA0: объекты 0xF, 0x34 и для слотов i = 0..9: 0x11+i (иконка), 0x1B+i (название), 0x25+i (номер)
    weapon_belt_objects = (function()
        local t = { 0xF, 0x34 }
        for i = 0, 9 do t[#t + 1] = 0x11 + i; t[#t + 1] = 0x1B + i; t[#t + 1] = 0x25 + i end
        return t
    end)(),
    -- та же панель целиком (бит 0x200000: на деле — варианты ответа «кто идёт?», K.challenge)
    slot_panel_objects = (function()
        local t = { 0x661, 0x857, 0x858 }
        for _, b in ipairs({ 0x868, 0x874, 0x880, 0x88C, 0x898, 0x8A4 }) do for i = 0, 11 do t[#t + 1] = b + i end end
        return t
    end)(),
    -- иконки предметов — модели inventory\*.rf2: vital.dll!sidGetSmallModel(SID, буфер) -> имя, к нему «_small»
    -- (Xenus+0x10690), verender2!VE_GetRF2Id(имя) -> номер, HUD_AddObject_Model(номер объекта, слой, float[2] x,y,
    -- float[16] матрица, модель, цвет) — hud.item_model / hud.add_model. Свои объекты модов — 2900..2999.
    own_objects = { 2900, 2999 },
    -- подсказки: game.dll!tutorialShow(номер) -> таблица записей по 0x90 (-0x88 номер, -4 номер текста, +0 «не показывать»,
    -- +4 время следующего показа), текст — game.dll+0xCA700(номер текста, буфер), окно — msgSendOutside(3, 0x80E0, текст, номер)
    -- такси: обработчик Xenus+0x57083 ставит байт [taxi_flag] = 1 и открывает HUD_ShowInventory(5, 0) — окно карты
    -- с точками такси (mapGetTaxiPoints, taxiGetPriceToSMID); ядро такое окно модам не отдаёт (hud.taxi_window())
    taxi_flag = 0x258C498,
    tutorial_msg = 0x80E0, tutorial_text_fn = 0xCA700, tutorial_cooldown = 30,
}

-- Карта (вкладка «Карта»): рисует XenusTextures.dlv в текстуру материала FULLMAP, Xenus показывает её часть.
--   DLV_MapShift(сдвиг x, сдвиг y, точки маршрута, число точек, флаг цели) (cdecl) — нарисовать карту со сдвигом;
--   затем DLV_MapReplacePoint() (#8). Сдвиг — [shift_x], [shift_y] (Xenus меняет при перетаскивании, не чаще 70 мс).
--   Маршрут игрока: [route_n] (до 20) точек по 0xC байт (float x, y, z мира) с route_pts; флаг цели —
--   [target_on] ≠ 0 и [target_off] = 0. Окно показывает из FULLMAP область uv (0.1333..0.8677, 0.2363..0.7646)
--   в прямоугольнике 752×541 px (Xenus+0x40CB8).
K.map = {
    shift_x = 0x2594290, shift_y = 0x2594294, route_n = 0x258C4A0, route_pts = 0x258C4A4, route_max = 20,
    target_on = 0x258C33C, target_off = 0x25941D0,
    -- управление как у окна игры (Xenus+0x40920, +0x541C0, +0x24A30): координаты мыши — виртуальные 800×600,
    -- карта в прямоугольнике (11, 43)-(763, 584), центр (387, 313) — фокус камеры при сдвиге 0; клетка мира
    -- (20000 ед.) = 17 px карты. Сдвиг — мышь у края: x < 107 / x > 667, y < 139 / y > 488 -> ±17 раз в 70 мс.
    -- ЛКМ по карте — подробный вид клетки: [zoomed] = 1, DLV_MapScale(1, Δклетки x, Δклетки z, Δx, Δz мира от
    -- фокуса); повторный ЛКМ — DLV_MapScale(0, 0, 0, 0, 0), [zoomed] = 0. Фокус — vital clGetFocus(4).
    zoomed = 0x259429C,
    rect = { 11, 43, 763, 584 }, center = { 387, 313 }, cell_px = 17, cell = 20000,
    edge = { 107, 667, 139, 488 }, step = 17, step_ms = 70,
    -- ПКМ по карте (Xenus+0x4C9F0): точка маршрута в мире под курсором: x = фокус.x + (vx − 387 + сдвиг x)/17·20000,
    -- z = фокус.z − (vy − 313 + сдвиг y)/17·20000; ближе √225e6 = 15000 к точке маршрута — убрать её (к последней —
    -- сбросить маршрут); первая точка — цель компаса: [compass_on] = 1, [compass_xz] = x, [compass_xz + 8] = z
    -- Xenus+0x1AF80 каждый кадр: игрок ближе √near2 (150 м) к первой точке маршрута — точка снимается (последняя — и цель)
    near2 = 225000000, compass_on = 0x258C33C, compass_xz = 0x258C344,
    uv = { 0.1333, 0.2363, 0.8677, 0.7646 }, view = { 752, 541 },
    material = "FULLMAP",
}

-- Камера: Xenus+0x25D5DF0 — указатель на текущую камеру, +0x10 — её поворот вокруг вертикали (радианы).
-- Компас ставит метку цели T так: θ = atan2(Pz − Tz, Px − Tx) − yaw − π/2; x = cx + sin θ · r, y = cy + cos θ · r.
-- vital!wldTraceSegment, последний аргумент (разбор 0x55023090)
K.trace = {
    no_objects = 0x4,          -- не проверять объекты (сущности)
    decor = 0x2,               -- проверять и объекты с пометкой 8 (лавочки, урны); без него их не видно
    skip_soft = 0x8,           -- мимо полигонов с пометкой 0x10
    skip_0x40 = 0x40,          -- мимо полигонов с пометкой 0x40
    with_marked = 0x1,         -- и полигоны с пометкой 4
}
-- Точка юнита (+0x20) у стоящего игрока — таз: выше земли на 118.5 (замер трассировкой вниз, 2026-10-13)
K.player_pelvis = 118.5
K.camera = { ptr = 0x25D5DF0, yaw = 0x10,
    pos = 0x04, pitch = 0x14, fov = 0x20,                    -- позиция 3 × f32, тангаж, угол обзора (рад)
    -- матрица вида 3×3 по +0xD8 (строки по 0x10): оси — СТОЛБЦЫ. Вправо (+D8, +E8, +F8), вверх (+DC, +EC, +FC),
    -- вперёд (+E0, +F0, +100): вперёд совпадает с рысканием компаса (−sin yaw, cos yaw) и тангажом, вправо = вверх × вперёд
    view = 0xD8, view_row = 0x10 }

-- Мир — сетка 128×128 кусков (SMID = строка·128 + столбец, столбец с 1): vital.dll!wldGetSMIDbyPoint(float[3]).
-- Столбец = floor((x + смещение) · масштаб + 1), строка = floor((z + смещение) · масштаб); смещение и масштаб —
-- переменные vital.dll (+0xC9F60, +0x43E878), задаются при загрузке уровня (wldSetCellSize).
-- map\WORLD.MAP: i32 число, затем записи (u16 SMID, u16 плитка, u8 поворот 0..3, u8 флаги); плитка — номер
-- в mapdata\list.ini (nameN, levnameN — кусок уровня .LV2, bmpnameN — значок 51×51 для редактора карты).
K.world = { grid = 128, cell_offset = 0xC9F60, cell_scale = 0x43E878 }
-- Отложенные сущности клетки (game.dll): загрузка клетки 0x620B62D0 кладёт в список t_staticmesh+0x867C номера
-- сущностей с «Layer Flags» ≠ 0, CreateOnTriger ≠ 0 или непустым CreateOnCondition; FUN_620B6DF0 раз в 10 с
-- (DrawFrameTime, следующий срок — 0x627F57BC) по SmLst: проходит (бит времени суток 0x620B00B0 не стоит, триггер
-- поставлен, условие ИСТИННО — разбор 0x620AB750, счёт 0x620AC450) и нет на сцене (EN_GetPidByInitPid) —
-- stCreateEntity; не проходит и есть — VehicleStackRemove + удалить. Задания (missionSMIDLoaded 0x620B8450,
-- missionWasTaken 0x620B88B0) ставят SID наоборот — при ЛОЖНОМ условии.
K.deferred = { list = 0x867C, tick = 0xB6DF0, period = 10.0, next_time = 0x7F57BC, cell_load = 0xB62D0,
	cond_parse = 0xAB750, cond_eval = 0xAC450, time_period = 0xB00B0 }

-- Вступление новой игры (game.dll, смещения от 0x62000000; разбор 2026-11-09 по SDK + PDB):
-- фаза сюжета — 0x627F585C, счётчик сцены — 0x627F5860. FUN_620C2FF0: если стартовый SMID (0x62116CE4) = 3850,
-- то intro_start FUN_620C49E0 (предзагрузка Scene-1b-2..7 через vtable+0x20 менеджера катсцен, запуск 1b-1 со
-- звуком 1B-1.WAV, фаза 3). cs_play FUN_620C4780 (имя, SMID). cs_end FUN_620C42B0 — сообщение 0x141 gameMsgHandler:
-- в фазе 3 играет «Scene-1b-<n>» в SMID smids[n-1]; n > 7 — фаза 4, missionTake(9000), таймер 2 с -> «city».
-- keep_cells FUN_620C27D0: в фазе 3 держит загруженными smids ±1. Игрока не переносит — он на stpt kind 0 куска 3850.
K.intro = { phase = 0x7F585C, scene_n = 0x7F5860, start_smid = 0x116CE4, smids_tab = 0x116D40,
	smids = { 6531, 6534, 6535, 6537, 6538, 6538, 3850, 3849 },
	start = 0xC49E0, check = 0xC2FF0, cs_play = 0xC4780, cs_end = 0xC42B0, cs_stop = 0xC4500,
	keep_cells = 0xC27D0, msg_cs_end = 0x141, mission = 9000 }

-- Озвучка реплик (разбор 2026-11-15, vital.dll от 0x55000000; доозвучка Сола — tools/voice):
-- запись строки resource.qrc (str_read FUN_55064A10 через resGetStringEx): [FF|FE][FC|FE], s16 n + текст,
-- s16 n + путь озвучки, s16 n + третья строка, s16, s16. Путь «Saul Myers(32)\\<номер>.wav» -> файл
-- SOUNDS\\VOICES\\DLG00032\\<номер>.OGG («(N)» -> DLG%05d); у озвученных маркер FE FE. Файлы .OGG — RIFF WAV
-- (заголовок PCM 44100/моно/16) с потоком Ogg Vorbis в чанке data. game.dll t_walkunit::readmsg 0x62098B30 играет
-- sounds\\voices\\%s. ZRes: заголовок 0x108 (ZRes, u32, 32 пары [смещение, число]), данные, каталоги по 12 байт
-- (u32 номер, u32 смещение, u16 размер, u16 метка) сразу за данными; правка — res_update 0x55054130
-- (не длиннее — на место, иначе в конец данных) + res_lines 0x55054050 (каталоги и заголовок заново).
K.voice = { str_read = 0x64A10, res_get_ex = 0x64950, res_update = 0x54130, res_lines = 0x54050,
	readmsg = 0x98B30, sol_dir = 'DLG00032', sol_name = 'Saul Myers(32)', header = 0x108, entry = 12 }

K.flags = {
    entity_unit       = 0x100000,   -- t_entity+0x38: сущность — юнит
    car_usable        = 0x40,       -- t_car+0x930: игроку можно садиться (ставят миссии, смерть водителя)
    car_abandoned     = 0x80,       -- t_car+0x930: ставится вместе с 0x40 при смерти водителя/взрыве/выстреле
    car_door0_anim    = 0x800000,   -- t_car+0xC78, см. K.car.door_state
    car_door1_anim    = 0x1000000,  -- t_car+0xC78
    state_dead        = 10,         -- +0x938
    focus_player      = 10,         -- clGetFocus(10)
    side_player       = 9,          -- GetUnitSide(id) == 9 — игрок
}

-- Сетевая игра. vital.dll!stMode: 0 — нет игры, 1 — одиночная, 2 — просмотр демо (DEMOPLAY), 3 — сервер, 4 — клиент
-- (5 — загрузка сохранения, сразу становится 1). stStartSession(режим) (vital #665): сервер — game.dll+0x16FD7 (3),
-- клиент — game.dll+0xFFDC (4), когда сервер прислал имя карты. Ключи -CTFSERVER / -CONNECT ставят байт net_flag = 2.
-- «Загрузка окончена» — msgSendOutside(3, 0x80FC, 0, 0): Xenus ставит flagEOFLoading = 1 и HUD 0x10150; пока флаг 0,
-- Xenus каждый кадр рисует экран загрузки и прячет HUD. Шлют только gameLoad и scenaryNewFrame (0x620C2350, шаг 1,
-- после 200-го кадра), а scenaryNewFrame игра зовёт лишь при stMode 1/2 (game.dll+0x13F0C) — в сети его нет.
K.net = {
    mode = { none = 0, single = 1, demo = 2, server = 3, client = 4, loading = 5 },
    net_flag = 0x11F21C,         -- u8, game.dll + это: 2 — сетевая игра (ключи -CTFSERVER / -CONNECT)
    client_flag = 0x11F218,      -- i32, game.dll + это: 1 — клиент (-CONNECT)
    dedicated = 0x11F4CC,        -- i32, game.dll + это: -DEDICATED
    msg_loaded = 0x80FC,         -- msgSendOutside(3, это, 0, 0)
    loaded_frame = 200,          -- scenaryNewFrame ждёт столько кадров (lFrameNumber), как и мы
    eof_loading = 0xDE3928,      -- u8, Xenus.exe + это: flagEOFLoading
    hud_flags = 0x2561104,       -- u32, Xenus.exe + это: HUDData.CurrentHUDFlags
    hud_set = 0x4B740,           -- Xenus.exe + это: HUD_SetElements(флаги), cdecl; создаёт элементы при переходе бита 0→1
    -- машины (vital.dll!machine): запись 0xD8C, +0 u16 номер, +4 состояние (2 — в игре); всего 0x1F; 1 — сам сервер
    machine_size = 0xD8C, machine_state = 4, machine_max = 0x1F,
    -- данные машин сервера (game.dll!sv_mdata): запись 0x110
    mdata = 0x11D128, mdata_size = 0x110,
    md_team = 0x4,               -- u8: 0 — красные, 1 — синие
    md_respawn = 0x6C,           -- i32: 1 — просит возрождения (сообщение 0x6E), сервер снимает, когда возродил
    md_respawn2 = 0x64,          -- i32: снимается вместе с md_respawn
    md_pid = 0x104,              -- i16: номер, выданный игроку при последнем возрождении
    msg_respawn = 0x6E,          -- клиент -> сервер: «возроди»
    -- EN_GetFreePID(вид): 1 — локальный номер 0xC01..0xFFE (сущность живёт только на этой машине, по сети не идёт),
    -- 2 — сетевой (их сервер передаёт клиентам, так создаются игроки), 0 — по режиму: при stMode 3 (сервер) — 1,
    -- иначе 2 (setne + 1 в 0x55058B98) — серверу для сетевых сущностей нужен явно 2
    pid_auto = 0, pid_local = 1, pid_net = 2,
    msg_create_player = 0x73,    -- NETMSG_CREATEPLAYER, сервер -> машина: {u16 номер, точка, угол}; машина создаёт игрока
    focus_kinds = { 4, 1, 0, 0xA }, -- svSetFocus(машина, вид, номер) после возрождения
    -- точки старта: статика типа 'stpt' в части SmPtr[game + start_smid]; +0x28 вид (2 — красные, 3 — синие), +0xC точка
    start_smid = 0x116CE4, statics = 0x22C, statics_max = 0x2000, stpt = 0x73747074, stpt_kind = 0x28, stpt_pos = 0xC,
    start_free = 0x8320,         -- game.dll + это: «место свободно» (ecx = точка мира) — нет тел в кубе ±100
    -- канал ядра: надёжные сообщения с этими номерами (игра использует до 0xA1) ловит перехват gameParseReliable
    -- и отдаёт Lua-событием «netmsg»(номер, пакет, отправитель); пишутся bpWrite*, читаются netRead*
    bp_msg_first = 0xF0, bp_msg_last = 0xFE,
    buymenu_open = 0x7F56C4,     -- i32, game.dll + это: меню покупки открыто (F3, buymenuCreate)
    teammenu_open = 0x7F56D4,    -- i32, game.dll + это: меню смены команды открыто (F2)
    msg_menu_hide = 0x8076,      -- msgSendOutside(3, это, 0, 0): Xenus убирает меню (так закрывает их игра)
    msg_world = 0xF0,            -- сервер -> клиенты: время суток и погода
    msg_buy = 0xF1,              -- клиент -> сервер: купить {раздел, товар}
    msg_buy_result = 0xF2,       -- сервер -> клиент: {успех, деньги, причина}
    msg_money = 0xF3,            -- сервер -> клиент: деньги его игрока (раз в WORLD_PERIOD)
    client_server_machine = 2,   -- svSendMessage(это, …) на клиенте — серверу (как камера смерти, 0x620CF90F)
    -- погода — в Xenus.exe (+ это): каждый игровой час выбирается СЛУЧАЙНО (у каждой копии своя), 0x5901C780
    weather = {
        hour = 0x25941AA,        -- u16 час (из игры)
        counter = 0x25941B0,     -- u16
        kind = 0x25941B4,        -- i32 текущая погода
        next = 0x25941B8,        -- i32 следующая
        last_hour = 0x25941C8,   -- i32 час последнего выбора (≠ hour — выбрать заново)
        rain = 0x25941CC,        -- u8 дождь (ответ на 0x807F)
        thunder = 0x25941CD,     -- u8
        keep = 0x25941CE,        -- u8
        -- принудительная погода (выбор Xenus.exe 0x5901CAFF): флаг != 0 — текущая и следующая берутся отсюда
        force = 0x2594680,       -- u8
        force_kind = 0x2594684,  -- i32
        force_next = 0x2594688,  -- i32
        minute = 0x25941AC,      -- u16 минута (по ней погода перетекает текущая -> следующая)
        -- Дождь (Xenus 0x5901CB20): флаг rain переключают только сообщения msgSendOutside(3, 0x8078 вкл / 0x8077
        -- выкл, {u16 [rain_sound], u16 0}, 3) при переходе с дождливой погодой (1 и 6): до rain_minute — по текущей,
        -- после — по следующей; включение — только при [rain_allow] != 0. Пара без дождя флаг не снимает.
        rain_on = 0x8078, rain_off = 0x8077, rain_sound = 0x25941D4, rain_allow = 0x2594460, rain_minute = 30,
    },
    -- скорость игрового времени: vital.dll + это, f32 = 0.96 / X (tdmSetScale(X); игра ставит X = 60). 0 — часы стоят
    time_scale = 0xADB008,
}

-- Команды UseCommand(seat, user, cmd, _) юнитов-техники (user — второй аргумент, индекс в sv_ent)
K.use_cmd = { get_in = 2, get_out = 7 }
-- game.dll + это: (short юнит, short техника, short команда, int место) — сообщение 0x99 «юнит использует технику»
-- (svSendMessage); так система трафика сажает водителя за руль: (водитель, машина, 2, 1) (0x620A8429)
K.unit_use_vehicle = 0xCD8C0
-- game.dll + это: t_walkunit::svInitInCar(this, int техника) — посадить сразу: +0x101CE = техника, тело +8 |= 0x108,
-- технике сообщение 0x80DC (её водитель), AutomatSetState(30) «водитель» (0x620A17C0). Сообщение 0x99 выше у копии
-- машины мультиплеера не сажало (водитель оставался на крыше, проверено в игре 2026-10-20)
K.unit_init_in_car = 0xA17C0
-- t_car::CheckProximity (0x620336C0): впереди ('play' / 'enpc', ближе obstacle_dist см) -> stop = 1, ИИ тормозит;
-- no_stop ≠ 0 — не останавливаться. Размер корпуса — +0x1F0 (x ширина, z длина)
K.car_ai = { stop = 0x10C4, no_stop = 0x10C8, obstacle_dist = 1200 }   -- 7: выйти (мёртвого водителя игра удаляет)

local function fourcc(s) return (s:byte(1) << 24) | (s:byte(2) << 16) | (s:byte(3) << 8) | s:byte(4) end
K.fourcc = fourcc
-- enpc — прохожие и сюжетные люди; mhtm — бойцы фракций и солдаты (тоже люди, тот же скелет)
K.types = {}
for _, t in ipairs({ "play", "ecar", "enpc", "mhtm", "robo", "mdog", "mjgr", "bird", "ehel", "etnk", "ntnk", "epln", "eshp", "esam", "evul" }) do
    K.types[t] = fourcc(t)
end

-- Управление t_player (game.dll). У каждого игрока два объекта: серверный sv_ent[id] (логика) и клиентский
-- cl_ent[id] (тот же класс t_player). Игрок в фокусе в t_player::clRcvMsg(3) (0x62068AA0; vital.dll зовёт режим 3
-- только для cl_ent[фокус]) пишет клавиатуру в СВОЙ клиентский объект; t_player::StateManual (0x62071C80) в начале
-- кадра копирует блок управления 0x110 байт из cl_ent[id]+ctl в себя, обнуляет источник и берёт углы cl+0x2C..0x34.
-- Значит, второго t_player (куклу) водит тот, кто пишет в его клиентский объект.
--   ctl  +0x10224 f32 вперёд/назад = ось * DrawFrameTime (StateManual делит на время кадра; автобег +0x1A344 пишет dt)
--   +0x10228 f32 вбок (клавиши 0x28/0x29) так же; +0x1022C u32 флаги клавиш; +0x10230 i32 число событий,
--   +0x10234 байты событий (выбор слотов 0x14..0x1D, меню, инвентарь, диалоги — действия ЛОКАЛЬНОГО интерфейса).
-- Флаги (kmGetKeyState(действие, режим) в clRcvMsg): 0x1 — д.0xA нажато, 0x8 — д.0xA держится (действие 0xA —
--   АТАКА: у куклы без своего оружия -> падение в t_laserweapon::DoCreateBullet, проверено), 0x2 — д.0xB держится,
--   0x4 — д.7 нажато (использовать предмет перед собой), 0x400 — д.7 держится (бомба), 0x20 — д.6 (огонь / бомба),
--   0x40/0x80 — д.0x2E/0x2F, 0x2000 — д.0x73, 0x800 — д.0x6F, 0x100 — инвентарь (msgShowInventory).
-- Глобальные данные игрока, которые t_player читает как «свои»: оружие в руках game+0x11F72C (StateManual,
-- UpdateNetTable -> поле 4 сетевой таблицы -> +0x100B8 у клиентского объекта -> модель оружия в GetModelName),
-- кэш SID снаряжения 0x11F704/708/70C (AdjustNewParams при создании выдаёт одиночный стартовый набор).
-- Создание игрока как в сетевой игре (0x62008230): pwNewInitBuffer('play'): pid, flags, the origin, the angles,
-- TurnAngle 10, xSize 30, ySize 100, zSize 30, mass 80, Mode 1, Skin Kind (команда); svCreateEntity.
-- Модель: GetModelName = mdlGetString(+0xAD8) [+ ";actors\myers_red.skn"/"_blue" если флаг сети == 2, команда
-- +0x1A1D4] + модель оружия по +0x100B8.
-- Модель оружия игрока (t_wpnmodel, game.dll): то, что в руках и стреляет. Родная сеть показывает оружие чужого
-- игрока её сетевой таблицей (UpdateNetTable 0x62026EC0, класс 0x62119E80): поля 0..11, типы 9 short / 8 byte /
-- 1 long: 0 +0x8F8, 1 патроны (vfunc 0x98), 2 состояние +0x938 (выстрел, перезарядка; бит 0x1000 при +0x8FE 0x15/0x18),
-- 3 +0x942, 4 +0x908, 5/6 параметры оружия, 7 перезарядка (svGetReloadAddon), 8 SID оружия в руках (+0x8FA),
-- 9, 10 модель (sidGetModelID), 11. Смена оружия — svChange(SID) (vfunc 0x9C).
K.wpnmodel = {
    nvt = 0x10, weapon_sid = 0x8FA, state = 0x938,
    nvt_types = { [0] = 9, 8, 1, 8, 9, 8, 8, 8, 9, 8, 9, 8 },
}
-- Автомат сюжета (game.dll scenaryNewFrame 0x620C2350): шаг game+0x7F585C (1..7 — начало игры, дальше — катсцены
-- миссий, напр. 0xF), подшаг +0x7F5860. Катсцену запускает game+0xC4780 (ядро: событие "cutscene", cutscene.play).
K.scenary = { step = 0x7F585C, sub = 0x7F5860, play = 0xC4780 }
K.player_ctl = {
    fwd = 0x10224, strafe = 0x10228, flags = 0x1022C, ev_count = 0x10230, ev = 0x10234, size = 0x110,
    angles = 0x2C, autorun = 0x1A344, team = 0x1A1D4, wpn_index = 0x100B8,
    -- оружие в руках, которое видят другие: у КЛИЕНТСКОГО объекта +0x100B8 & 0x1F — индекс в таблице оружия
    -- game+0x7EF1B0 (32 × {i16 SID, i16 вид}). Глобальное g_weapon в одиночной игре 0 (его пишет обработчик выбора
    -- оружия сетевого интерфейса 0x6200F698 из +0x1A134) — для куклы его подставляем на время UpdateNetTable.
    weapon_table = 0x7EF1B0,
    infocus = 0x1A138,                         -- i16 номер того, что под прицелом (t_player::SetInfocusPID: рамка, «Поговорить»)
    selected_weapon = 0x1A134,                 -- i32 SID выбранного ПРЕДМЕТА (нож — да, пистолет — нет: 0x1FFF)
    weapon_model = 0x1A098,                    -- ptr модель оружия игрока (t_wpnmodel, сущность 'mwpn', CreateWeapon)
    -- Сетевая таблица игрока (nvt, указатель +0x10; класс 0x6211A310: {тип, смещение} на поле). Её заполняет
    -- t_player::UpdateNetTable на серверном объекте, клиентский объект получает её (readmsg) — по ней родная сеть
    -- показывает чужих игроков. Поля: 0 позиция (0x0B), 1 B здоровье (+0x1F4), 2 B флаги +0x19FB0, 3 H +0x19FB2,
    -- 4 H оружие в руках (индекс в weapon_table | перезарядка<<5 | параметры), 5 B +0x6475, 6 B +0x6474 (состояния
    -- анимации), 7 H +0x100DC, 8 H флаги +0x19FB4, 9 B патроны (только у игрока в фокусе), 10 H угол +0xB98,
    -- 11 угол2 (0x12) +0xBA0. Значение поля: nvt + смещение + 0x14, перед ним маска «изменено» по клиентам.
    -- Поле изменено -> метка sv_bits[номер][клиент] |= 4 (конец UpdateNetTable, cur_wclient = клиент 0..0x1D).
    nvt = 0x10,
    nvt_types = { 8, 8, 9, 9, 8, 8, 9, 9, 8, 9 },   -- поля 1..10: 8 — байт, 9 — short; 11 — угол2
    -- поле 4 (оружие в руках) = индекс в weapon_table для sidGetClosestSID(SID) | (#Range & 7) << 5 |
    -- ((Caliber & 0x3F) << 2 | Bullet Kind & 3) << 8 (Caliber, Bullet Kind — у патрона "*bullet sid"); так считает
    -- UpdateNetTable (0x62064A83), но из глобального SID, которое в одиночной игре 0 — считаем по модели оружия
    -- (+0x8FA: 0 — пустые руки, большие номера вроде 8191 — динамические копии предметов sidCreate, НЕ пусто)
    nvt_clients = 0x1E,
    g_weapon = 0x11F72C,                       -- game.dll + это: i32 SID оружия в руках «игрока»
    g_saved = { 0x11F6FC, 0x11F704, 0x11F708, 0x11F70C, 0x11F710, 0x11F72C, 0x11F738,   -- пишут методы t_player
                0x7F56D4, 0x7F56E4, 0x7F56E8 },
    move_flags = 0x1 | 0x2 | 0x8 | 0x40 | 0x80 | 0x2000,     -- без огня, «использовать», бомбы, инвентаря
    edge_flags = 0x1 | 0x40 | 0x80,           -- «нажато» (режим 0): один кадр
    init = { turn = 10.0, xsize = 30.0, ysize = 100.0, zsize = 30.0, mass = 80.0, mode = 1 },
}

-- Системы кадра одиночной игры (game.dll + RVA): gameNewFrame (0x62013F0C) зовёт их только при stMode 1/2 — в родной
-- сети ни одна не работает. Имена — из строк профилировщика перед вызовами. Заселяют мир случайно у каждой копии:
K.game_systems = {
    gtime = 0xAFF00, scenary = 0xC2350, music = 0xBC460, rain = 0xC0CE0, trade = 0xCA080, dlg = 0xAA930,
    au = 0xA2350, vision = 0xCE320, pb = 0xBE210, fish = 0xAE820, rambler = 0xC1190, patrol = 0xBF1D0,
    car = 0xA7740, sleep = 0xC6D60, ftm = 0xAF6D0, mission = 0xB8CC0, tutorial = 0xCA350, bird = 0xA2AB0,
    hel = 0xB1310, ship = 0xC5260, jaguar = 0xB2DF0, plane = 0x17830, rat = 0xC1A30, weather = 0xCE9E0,
    bf = 0xA6CC0, snake = 0xC6F90, chardlg = 0xA8910, cpm = 0xA9000, radio = 0xC0B90, mobile = 0xBB480,
}
-- pb — городские прохожие (0x620BE210, Init State 5), rambler — бродяги, patrol — патрули, car — городской трафик,
-- fish/bird/rat/snake/jaguar — животные, hel/ship/plane — вертолёты, катера, самолёты.
K.mp_blocked_systems = { "pb", "rambler", "patrol", "car", "fish", "bird", "rat", "snake", "jaguar", "hel", "ship", "plane" }

-- Клиентские сущности (vital.dll clDrawFrameEnd 0x5503BA8E..0x5503BB4F): так клиент сетевой игры создаёт чужие сущности
-- (игроков, машины) — только клиентский объект в cl_ent, без серверной логики. Создание: EN_New(тип, 2) -> +8 тип,
-- +0x14 номер, +0x1A4 = 0 (не «камера следует») -> vfunc 0x4C readmsg(1, пакет) -> pwNewInitBuffer + vfunc 0x0C write
-- + msgEntityWasCreated(0, буфер) -> cl_ent[номер] = объект -> vfunc 0x58 LinkToQueue -> clUpdateRoomLinkFor(номер).
-- Обновление: readmsg(2, пакет), пакет = [11 бит длина][nvtMakePacket(таблица)] (как t_player::writemsg(2)).
-- Удаление (0x5503BC0F): vfunc 0x5C UnlinkFromQueue -> (+0x38 & 1) wldRoomLinkEntity -> EN_Delete -> cl_ent = 0 ->
-- msgSendOutside(3, 7, номер, 0). Пакет t_netpacket 0x420 байт: данные +8, чтение +0x408, запись +0x414 (t_bitptr).
-- Таблица (nvt): метка 'TVNZ' (0x5A4E5654), +4 класс, +0xC маска изменённых.
-- Класс — массив записей по 8 байт {u32 тип, u32 смещение} до типа 0 (смещения заполняет игра); число полей —
-- таблица +8. Поле i: маска «изменено» по клиентам — таблица + 0x10 + смещение, значение — + 0x14 + смещение,
-- размер значения — ceil(бит / 8), бит типа — vital.dll + 0xB13D8 (u32 на тип; тип 0x0B позиция заполняется при
-- запуске). nvtSetMark(таблица) помечает изменёнными все поля для cur_wclient (−1 — для всех). nvtSave копирует эту
-- область целиком (vital 0x5503E4C0). Пеший юнит (t_walkunit::UpdateNetTable 0x62098680): 0 позиция, 1 и 3 углы
-- (упакованы), 2 угол +0xBA0, 4/5/6 анимация +0x6475/+0x6474/+0x6476, 7/8 флаги +0x101C0/+0x101C2, далее прочее.
-- Начальное сообщение пешего (t_walkunit::writemsg(1) 0x62098980, после типа): позиция, 3 word размер +0x1F0, byte
-- модель +0xAD8, бит «есть SID» [+ short SID +0x8EC], byte +0x1015D, byte +0x100E4, бит (+0x38 & 2).
K.nvt = { bits = 0xB13D8, cls = 4, count = 8, mask = 0x10, value = 0x14 }
K.clent = {
    vt_readmsg = 0x4C, vt_write = 0x0C, vt_link = 0x58, vt_unlink = 0x5C,
    packet_size = 0x420, pk_read = 0x408, pk_write = 0x414, len_bits = 0xB,
    msg_deleted = 7, camera_flag = 0x1A4, pid_from = 3800, pid_to = 4094,
    net_class = { play = 0x11A310, mwpn = 0x119E80,      -- game.dll + это: классы сетевых таблиц (GetNetClassInfo)
                  enpc = 0x11A6B8, mhtm = 0x11A6B8 },     -- пешие (t_walkunit::GetNetClassInfo 0x62098620)
}

-- Разбор пакетов клиента (vital.dll, RVA; функция без экспорта, её зовёт clNewFrame +0x47 после msgClSend(2, 0, 0)).
-- netReceive -> записи подряд без длины: номер = netReadShort (+0x3B855); номер < 0 — служебное; номер >= 0 (+0x3B94C):
-- 3 бита флагов -> создание (cl_ent пуст: EN_New, readmsg(1)) / флаг 4 обновление readmsg(2) (+0x3BB72) / флаг 2
-- удаление. Номер < 4096 игра не проверяет: краш P-06 (crash.txt 15.10, EBX = 18100, EIP = vital+0x3BB72) —
-- предыдущая запись прочитана не тем числом бит. Ядро (core/mp/clguard.cpp) бросает остаток такого пакета и пишет в
-- журнал, чья запись была перед испорченной; Lua: clguard.stats().
-- Возрождение одиночной игры после смерти: t_deathcamera::svAdjustCamera (game.dll 0x620CED10), ветка stMode 1
-- (0x620CEE84): точка больницы из параметров менеджера (managerGetParamValue(1, 2) -> ZSGetParamDbl ×3), mapLoadSM;
-- здоровье частей 1.0, +0x938 = 0, SelectWeapon(0) (до 0x620CEF44); 0x620CEF49..0x620CF10E — стоимость вещей
-- (#1000/#1002, параметры SID) и штраф деньгами (+0x1014C); 0x620CF125..0x620CF26C — случайные вещи убираются (#1004),
-- пока не покрыта сумма; 0x620CF270 — перенос в больницу (+0x20, твёрдое тело +0xFC) и фокус; 0x620CF2D2 —
-- подсказка msgSendOutside(3, 0x806B, 1, 5) (аргументы снимает общий add esp, 0x40). Мультиплеер (bp.mpworld)
-- выключает точечно, остальное (лечение, перенос, фокус, сброс +0x1A224 в 0x620CF099) не трогает: деньги — nop ×6 на
-- money_write (mov [esi+0x1014C], eax), вещи — nop ×6 на items_call (call [#1004], аргументы снимает add esp, 0x10;
-- цикл кончается: счётчик edi убывает). (Переход через весь блок 0x620CEF49 -> 0x620CF270 проверен в игре
-- 2026-10-18: герой после возрождения снова мёртв, экран чёрный — не делать.)
-- hint_call — НЕ подсказка: msgSendOutside(3, 0x806B, 1, 5) — Xenus 0x590565B3 пишет вид 1 [0x59DE3900], время, 5000 мс
-- [0x59DE3908] и включает элемент HUD 0x20000 — выход экрана из черноты после возрождения (nop на нём — экран чёрный
-- навсегда, проверено в игре). Окно «очнулись в больнице» — подсказка tutorialShow('deth'): её выключает ядро
-- (hud.block_tutorial).
K.hospital = {
    money_write = 0xCF10E, money_bytes = "\x89\x86\x4C\x01\x01\x00",
    items_call = 0xCF23E, items_import = 0xE9460,   -- call [game+это] — #1004 (убрать вещь)
    hint_call = 0xCF2D2, hint_import = 0xE9238,     -- call [game+это] — msgSendOutside (#669)
    hint_tutorial = "deth",                         -- окно «очнулись в больнице» — tutorialShow('deth') (0x62013194)
}

K.clmsg = { parse = 0x3B6A0, read_pid = 0x3B855, pid_branch = 0x3B94C, update_call = 0x3BB72, next_packet = 0x3BCAC,
            record_loop = 0x3B850, next_record = 0x3BC97, max_pid = 4096 }

-- Трафик машин (game.dll, RVA): система кадра car 0xA7740 — до 5 машин (список 0x627F56C8), SID из 10 вариантов,
-- водитель enpc SID 0x30A + сторона (Init State 0x1E), машина Init State 1 (патруль) по метке eway (Init WpPID =
-- SMID << 16 | метка). Фары патруля: t_car::StatePatrol 0x32D80 — флаг +0xC78 & 0x8000000 = ночь (FUN 0xB00B0:
-- час < 10 или > 19); у игрока — сообщение 0xA2 (t_car::svRcvMsg 0x2D096). t_car::GetCarModelName 0x33C10.
K.traffic = { system = 0xA7740, list = 0x627F56C8, max = 5, is_night = 0xB00B0,
    car_flags = 0xC78, headlights = 0x8000000, has_driver = 0x2000000, driver = 0xB30, msg_lights = 0xA2,
    sids = { 64, 54, 65, 707, 715, 729, 730, 734, 78, 244 }, driver_sid_base = 0x30A }

return K
