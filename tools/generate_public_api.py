"""Generate Lua Studio metadata from the actual BP-Lua API. No game files needed."""
from pathlib import Path
import json, re
ROOT=Path(__file__).resolve().parents[1]
# name, human signature, meaning; only documented helpers appear in beginner view.
PUBLIC=[
("bp.entity.sid","entity","Старое совместимое имя bp.entity.get_sid: идентификатор SID игрового объекта."),
("bp.entity.name","entity","Старое совместимое имя bp.entity.get_name: получить локализованное имя объекта."),
("bp.entity.each","type_filter?","Старое совместимое имя bp.entity.iterate: итератор идентификаторов и указателей сущностей мира."),
("bp.entity.distance","first, second","Старое совместимое имя bp.entity.get_distance: расстояние в игровых единицах."),
("bp.player.ptr","","Старое совместимое имя bp.player.get_pointer: указатель игрока или nil вне игрового мира."),
("mem.alloc","size_bytes","Выделить буфер памяти заданного размера (1–67108864 байт). Возвращает указатель; освободить через mem.free. Управляется Rust-ядром."),
("mem.free","pointer","Освободить буфер, ранее созданный mem.alloc. Повторное освобождение отклоняется."),
("mem.process","","Вернуть статистику памяти процесса, включая lua_allocs и lua_alloc_bytes для Rust-ядра."),
("bp.player.money","","Старое совместимое имя bp.player.get_money(). Читает деньги игрока; нуждается в загруженном игровом мире."),
("events.on","event_name, callback","Подписаться на игровое событие, например init, frame или game_start."),
("events.off","event_name, callback","Удалить ранее зарегистрированный обработчик."),
("log.info","message","Записать сообщение в журнал мода."),
("host.reload","","Запросить безопасную перезагрузку Lua на следующем кадре."),
("bp.in_game","","Проверить, загружен ли живой игровой персонаж."),
("bp.message","text, play_sound?","Показать сообщение на игровом экране."),
("bp.player.is_alive","","Проверить, доступен ли живой персонаж."),
("bp.player.get_pointer","","Получить ссылку на игрового персонажа или nil в меню."),
("bp.player.get_id","","Получить идентификатор персонажа."),
("bp.player.get_money","","Вернуть количество денег игрока."),
("bp.player.set_money","amount","Установить количество денег игрока."),
("bp.player.add_money","amount","Прибавить или вычесть деньги."),
("bp.player.get_health","","Вернуть общее здоровье игрока."),
("bp.player.get_body_health","","Вернуть таблицу здоровья шести частей тела."),
("bp.player.heal_fully","","Восстановить здоровье игрока."),
("bp.player.get_armor","","Получить значение брони."),
("bp.player.set_armor","amount","Установить значение брони."),
("bp.player.get_position","","Получить X, Y, Z в игровых единицах; nil, если нет игрока."),
("bp.player.get_position_meters","","Получить X, Y, Z в метрах; nil, если нет игрока."),
("bp.player.get_stats","","Получить таблицу статистики персонажа."),
("bp.entity.find_by_id","entity_id","Найти объект мира по его ID."),
("bp.entity.get_id","entity","Получить ID игрового объекта."),
("bp.entity.is_valid","entity","Проверить, доступен ли игровой объект."),
("bp.entity.get_position","entity","Получить X, Y, Z в игровых единицах (100 единиц = метр)."),
("bp.entity.get_rotation","entity","Получить три угла поворота игрового объекта."),
("bp.entity.get_sid","entity","Получить SID игрового объекта."),
("bp.entity.get_name","entity","Получить название модели или персонажа из SID."),
("bp.entity.get_distance","first, second","Расстояние между объектами или координатами, в игровых единицах."),
("bp.entity.teleport","entity, x, y, z","Переместить объект в заданные игровые координаты."),
("bp.entity.iterate","type_filter?","Перебор объектов мира, опционально по типу FourCC."),
("bp.vehicle.get_current","","Текущий управляемый транспорт; nil, когда игрок пешком."),
("bp.vehicle.get_kind","vehicle","Вид транспорта: автомобиль, вертолёт, самолёт, лодка и другие."),
("bp.vehicle.get_health","vehicle","Здоровье транспорта от 0 до 1."),
("bp.vehicle.get_fuel","vehicle","Уровень топлива от 0 до 1 или nil без бака."),
("bp.vehicle.get_speed","vehicle?, time?","Скорость в м/с; без транспорта — nil."),
("bp.vehicle.get_speed_kmh","vehicle?, time?","Скорость в км/ч; без транспорта — nil."),
("bp.inventory.get_items","owner","Получить список предметов инвентаря персонажа."),
("bp.inventory.get_count","owner, item_sid","Количество предметов указанного SID."),
("bp.inventory.add_item","owner, item_sid, count?","Добавить предметы в инвентарь."),
("bp.inventory.remove_item","owner, item_sid, count?","Убрать предметы из инвентаря."),
("bp.inventory.get_weight","owner?","Текущий вес инвентаря."),
("bp.inventory.get_max_weight","owner?","Максимальный переносимый вес."),
("bp.time.get_date_and_time","","Вернуть час, минуту, день, месяц и год игрового мира."),
("bp.time.set_time","hour, minute?","Установить игровое время суток."),
("bp.time.add_hours","hours","Перевести игровое время вперёд или назад."),
("bp.time.set_date","day, month, year","Установить игровую дату."),
("bp.map.set_target","x, z","Указать цель маршрута на игровой карте."),
("bp.map.clear_target","","Удалить цель маршрута."),
("bp.map.get_route","","Получить текущий маршрут."),
("bp.map.add_marker","key, options","Добавить или обновить именованную отметку карты."),
("bp.map.remove_marker","key","Убрать пользовательскую отметку карты."),
("bp.dialog.show","speaker_sid, line, choices","Открыть пользовательский диалог и варианты ответа."),
("bp.dialog.is_active","","Проверить, открыт ли пользовательский диалог."),
("bp.dialog.select_choice","index","Выбрать вариант ответа открытого диалога."),
("bp.dialog.close","","Закрыть пользовательский диалог."),
("bp.journal.get_entries","max_count?, speaker_sid?","Прочитать историю записей журнала."),
("bp.missions.get_list","","Получить список текущих миссий."),
("bp.missions.get_active","","Получить активную миссию."),
("bp.side.get_name","side_id, language?","Получить название игровой фракции."),
("bp.side.get_rank","side_id","Получить отношение фракции к игроку."),
("bp.npc.spawn_actor","options","Создать NPC по описанию, указанному в таблице параметров."),
("bp.npc.remove_actor","entity","Удалить созданного NPC из сцены."),
("bp.npc.move_to","entity, x, y, z, run?","Дать NPC команду перейти к указанной позиции."),
("bp.texture.get_list","name_filter?","Получить перечень материалов и текстур, доступных движку."),
("bp.texture.list_layers","name_filter?","Перечисляет цветовые слои материалов, включая второй и последующие слои LAYERED/TERRAIN. Возвращает записи с layer (нумерация с 1), material, material_type, file, slot и данными загруженной текстуры. Новый API ядра: в архиве RC1 от 25 декабря доступно только прежнее перечисление первого слоя."),
("bp.texture.find_by_name","filename","Найти материал или текстуру по имени файла."),
("bp.sid.get_name","sid","Получить локализованное название ресурса."),
("bp.sid.get_model","sid","Получить путь к модели ресурса."),
]
# Keep the Lua ABI and legacy names exactly as the runtime exposes them.
TYPE={'i':'integer','u':'unsigned_integer','h':'short_integer','H':'unsigned_short','c':'byte','B':'unsigned_byte','b':'boolean','p':'pointer','s':'string','f':'float','d':'double','q':'integer64','v':'void'}
ROW=re.compile(r'^\s*\["([^"\n]+)"\]\s*=\s*\{"([^"\n]+)",\s*"([cstf])",\s*"([^"]+)"\},')
CLASS=re.compile(r'^    \["([^"\n]+)"\]\s*=\s*\{$')
KNOWN=re.compile(r'^\s*(\w+)\s*=\s*\{\s*"([^"]+)"\s*,\s*"([cstf])"\s*,\s*"([^"]+)"\s*\}\s*,?\s*(?:--\s*(.*))?$')
CONV={'c':'cdecl','s':'stdcall','t':'thiscall','f':'fastcall'}
# These descriptions follow known.lua comments and their actual Lua wrappers.
KNOWN_MEANING={
 'clGetFocus':'Возвращает индекс сущности sv_ent для указанного фокуса; режим 10 используется для получения игрока.',
 'stInventoryItemCount':'Количество предметов одного SID у указанного владельца.',
 'sidGetName':'Записывает название ресурса по SID в буфер CP1251.',
 'msgSendOutside':'Передаёт игровое сообщение движку. Использовать только документированные виды сообщений; общего контракта для всех кодов нет.',
 'EN_GetFreePID':'Получает свободный индекс сущности; в известных вызовах используются режимы 1 и 2.',
 'EN_RemoveFromScene':'Удаляет сущность из сцены; это удаление, а не временное скрытие.',
 'GetCurTime':'Возвращает время игрового таймера в секундах.',
 'pwNewInitBuffer':'Создаёт буфер свойств сущности указанного класса FourCC.',
 'pwDeleteInitBuffer':'Удаляет буфер свойств, созданный через pwNewInitBuffer.',
 'pwGetBufferSize':'Размер буфера свойств в байтах.',
 'pwGetBufferLong':'Читает числовое свойство из буфера по имени поля.',
 'pwSetBufferLong':'Записывает целочисленное свойство в буфер по имени поля.',
 'pwSetBufferFloat':'Записывает вещественное свойство в буфер по имени поля.',
 'pwSetBufferStr':'Записывает строковое свойство в буфер по имени поля.',
 'pwGetBufferVector':'Читает вектор из буфера по имени поля в массив из трёх float.',
 'pwSetBufferVector':'Записывает вектор из массива трёх float в буфер по имени поля.',
 'stInventoryGetCount':'Возвращает число ячеек инвентаря владельца (399 или 0 в известных вызовах).',
 'stInventoryGetItem':'Записывает SID и количество предметов выбранной ячейки в два выходных буфера.',
 'stInventoryAdd':'Добавление предметов указанного SID в инвентарь владельца через очередь команд.',
 'stInventoryRemove':'Удаление предметов указанного SID из инвентаря владельца через очередь команд.',
 'stInventoryGetMaxWeight':'Возвращает предел переносимого веса инвентаря в килограммах.',
 'sidGetSmallModel':'Записывает имя маленькой модели/иконки ресурса SID в буфер.',
 'kmDisable':'Отключает игровой ввод; режим 1 используется в окне инвентаря.',
 'kmEnable':'Включает игровой ввод обратно; режим 1 используется в окне инвентаря.',
 'tdmSetTime':'Устанавливает игровое время суток (час 0–23, минута 0–59).',
 'tdmSetDate':'Устанавливает игровую дату (день, месяц 1–12, год).',
 'logAddMessage':'Добавляет текст сообщения в игровую систему сообщений. Поддерживаемые флаги и кодировка CP1251 описаны в known.lua.',
 'gamecodeUseItem':'Применяет игровой предмет указанного SID у владельца.',
 'gamecodeGetAmountOfMoney':'Возвращает количество денег указанного владельца.',
 'gameGetMass':'Возвращает массу предмета SID в килограммах.',
 'haxGetFastItem':'Получает SID и количество предметов указанной ячейки панели быстрого доступа 1–9.',
 'asidSet':'Назначает SID слоту панели быстрого доступа 1–9; 0 очищает слот.',
 'asidSetActive':'Устанавливает активный предмет; смысл двух параметров уточняется по использованию в inventory.lua.',
 'hpGetCount':'Возвращает число строк игровой вкладки параметров персонажа.',
 'hpGetParamInfo':'Записывает название, значение и вид отображения строки параметров персонажа в выходные буферы.',
 'logGetPointer':'Возвращает указатель на кольцевой буфер блокнота.',
 'logGetLastMsgID':'Возвращает идентификатор последней записи блокнота.',
 'missionGetPointer':'Возвращает указатель на таблицу журнала миссий.',
 'missionGetActive':'Записывает номер активной миссии и подзадачи в два выходных буфера.',
 'missionSetActive':'Выбирает отслеживаемую миссию и подзадачу.',
 'gameGetPrice':'Возвращает цену одного предмета у указанного владельца/торговца.',
 'gameChangeAmountOfMoney':'Изменяет сумму денег у двух указанных владельцев на переданные величины.',
 'upgradeGetLevel':'Возвращает уровень улучшения экземпляра предмета по SID.',
 'gameGetUpgradeSkill':'Получает коэффициент навыка улучшения выбранного персонажа.',
 'upgradeGetParameterLevel':'Возвращает уровень отдельного параметра улучшения предмета.',
 'gameGetUpgradePrice':'Вычисляет цену выбранного набора улучшений у указанного персонажа.',
 'upgradeGetSidDescStr':'Записывает строку описания предмета в выходной буфер.'
}
# Documented as discovered, not automatically callable. SDK debug types resolve
# the exact machine argument list, but game semantics/validation are a separate step.
DISCOVERED_MEANING={
 'missionAccomplish':('Отмечает подзадачу миссии выполненной; SDK показывает третий параметр bSetTriger, отсутствующий в краткой записи reverse-notes. Не подключена к API.','docs/reverse/reverse-notes.md:169'),
 'missionRemove':('Удаляет миссию из журнала (по ID). Не подключена к API.','docs/reverse/reverse-notes.md:170'),
 'tdmSetScale':('Устанавливает масштаб времени суток; SDK называет аргумент minPerDay. В Steam и SDK статически подтверждена формула коэффициента 0.96/minPerDay; ноль недопустим. Соответствие реальному времени нужно проверить, краткое описание в старом плане недостаточно.','docs/reverse/PLAN-godot-remake.md:488; SDK vital.dll +0x446B0; Steam vital.dll +0x44200'),
 'tdmGetDateTime':('Возвращает указатель на структуру даты и времени. SDK подтверждает t_datetime_info*. Для модов пока используйте bp.time.get_date_and_time().','docs/reverse/reverse-notes.md:319'),
 'stInventoryMove':('Перенос предмета между инвентарями; Godot использует этот механизм как ориентир обмена без денег.','Godot src/ui/hud.gd:1076'),
 'tutorialShow':('Показывает встроенную обучающую подсказку. В ядре перехватывается HUD, но прямого Lua биндинга нет.','docs/reverse/reverse-notes.md:204'),
 'gameConParseCmd':('Разбирает строку консольной команды; ненулевой результат означает обработку команды. В ядре используется как точка перехвата.','docs/reverse/reverse-notes.md:19'),
 'gameIfDoorOpen':('В исследованной Steam-сборке заглушка, всегда возвращающая 1; не считать полноценной проверкой состояния двери.','docs/reverse/reverse-notes.md:735'),
 'gfOpen':('Открывает игровое архивное представление файла, если файл зарегистрирован в индексе ресурсов.','docs/reverse/reverse-notes.md:492'),
 'gfSize':('Размер открытого игрового файла в байтах.','docs/reverse/reverse-notes.md:495'),
 'gfTell':('Позиция чтения в открытом игровом файле.','docs/reverse/reverse-notes.md:495'),
 'gfSeek':('Меняет позицию чтения в открытом игровом файле; значения whence 0/1/2 описаны в исследовании.','docs/reverse/reverse-notes.md:495'),
 'gfRead':('Читает данные из открытого игрового файла в предоставленный буфер.','docs/reverse/reverse-notes.md:496'),
 'gfClose':('Закрывает ранее открытый игровой файл.','docs/reverse/reverse-notes.md:496'),
 'gfGetFileInfo':('Ищет запись индекса ресурса по имени; точная сигнатура требует дополнительной проверки.','docs/reverse/reverse-notes.md:496'),
 'GreenTPAddNPC':('Добавляет NPC в подвкладку «Персонажи».','docs/reverse/PLAN-godot-remake.md:215'),
 'GreenTPAddLocation':('Относится к списку подвкладки «Места», а не к указателю цели миникарты.','docs/reverse/PLAN-godot-remake.md:215'),
 'wldGetUnderwaterKind':('Проверяет тип нахождения указанной точки под водой; в Godot исследован в контексте проверки воды под игроком.','Godot src/game/player.gd:298'),
 'clGetEntityHideInfo':('Получает параметры режима скрытия сущности, исследованные при восстановлении камеры первого лица.','docs/reverse/PLAN-godot-remake.md:827'),
 'gameNewFrame':('Внутренний вызов движком каждый отрисованный кадр. Подписывайтесь на events.on("frame", callback), не вызывайте его вручную.','docs/reverse/reverse-notes.md:21'),
 'gameStart':('В исследованной сборке пустая заглушка.','docs/core/boiling-point-asi-docs.md:49'),
 'gameNewClient':('В исследованной сборке пустая заглушка.','docs/core/boiling-point-asi-docs.md:49'),
 'gameLoadUpdate':('В исследованной сборке пустая заглушка.','docs/core/boiling-point-asi-docs.md:49'),
 'gameAdjustEarParams':('В исследованной сборке пустая заглушка.','docs/core/boiling-point-asi-docs.md:49'),
 'gamecodeUse':('В исследованной сборке пустая заглушка.','docs/core/boiling-point-asi-docs.md:49')
}
NATIVE_MEANING={
 'missionTake':('Добавляет миссию по ID; если она уже есть, повторное добавление прекращается.','docs/reverse/reverse-notes.md:168'),
 'missionFailed':('Отмечает подзадачу миссии как невыполненную/проваленную.','docs/reverse/reverse-notes.md:169'),
 'mapLoadSM':('Подгружает кусок карты по SMID; исследовано для подготовки кат-сцен.','docs/reverse/reverse-notes.md:179'),
 'XCameraGet':('Получает состояние слота камеры; слот 1 исследован для переключения вида транспорта.','docs/reverse/reverse-notes.md:166'),
 'TrigerSet':('Устанавливает глобальный триггер сценария; формат и соответствие известным сценариям описаны в реверсе.','docs/reverse/reverse-notes.md:158'),
 'TrigerSetInTime':('Планирует изменение триггера на игровое время.','docs/reverse/reverse-notes.md:159')
}
# Labels intentionally describe scope, not unproven semantics.
CLASS_GROUP={
 't_player':'Игрок','Camera':'Камера','t_animation':'Анимация','t_entity':'Сущности','t_staticmesh':'Мир и карта','t_level':'Мир и карта','t_model':'Модели и ресурсы',
 't_npc':'NPC и ИИ','t_mhitman':'NPC и ИИ','t_walkunit':'NPC и ИИ','t_unit':'NPC и ИИ','t_car':'Транспорт','t_helicopter':'Транспорт','t_plane':'Транспорт','t_ship':'Транспорт','t_tank':'Транспорт','t_newtank':'Транспорт','t_robot':'Транспорт',
 't_rigidbody':'Физика','t_body':'Физика','t_walkbody':'Физика','t_verletmesh':'Физика','t_particle':'Эффекты','t_animdoor':'Анимация','ibuffer':'Анимация','t_resource':'Модели и ресурсы'
}
PREFIX_GROUP=[
 ('mission','Миссии и сценарии'),('quest','Миссии и сценарии'),('triger','Миссии и сценарии'),('scenary','Миссии и сценарии'),('greentp','Журнал и карта'),('log','Журнал и сообщения'),('tutorial','Интерфейс'),('hud','Интерфейс'),('radar','Интерфейс'),('pd','Интерфейс'),('trade','Торговля и предметы'),('upgrade','Торговля и предметы'),('inventory','Инвентарь'),('stinventory','Инвентарь'),('asid','Инвентарь'),('hax','Инвентарь'),('gamecodegetamountofmoney','Торговля и предметы'),('gamechangeamountofmoney','Торговля и предметы'),('gamegetprice','Торговля и предметы'),('gamegetmass','Инвентарь'),('gamecodeuseitem','Инвентарь'),('side','Фракции и отношения'),('sid','Модели и ресурсы'),('res','Модели и ресурсы'),('pw','Свойства сущностей'),('en_','Сущности'),('sv_ent','Сущности'),('hp','Игрок и параметры'),('clgetfocus','Игрок и камера'),('xcamera','Камера'),('camera','Камера'),('tdm','Время суток'),('getcurtime','Время суток'),('time','Время суток'),('map','Мир и карта'),('wld','Мир и карта'),('sm','Мир и карта'),('ai','NPC и ИИ'),('pm','Навигация'),('km','Ввод'),('snd','Звук'),('cd','Звук'),('gf','Игровые файлы'),('con','Консоль и диагностика'),('debug','Консоль и диагностика'),('w32','Консоль и диагностика'),('msg','Сетевые и игровые сообщения'),('proto','Сетевые и игровые сообщения'),('st','Состояние движка'),('sv','Сервер и сеть'),('cl','Клиент и отображение'),('game','Игровой интерфейс движка')]

def group(name,cls=None):
 if cls in CLASS_GROUP:return CLASS_GROUP[cls]
 if cls:return 'Класс '+cls
 lower=name.lower()
 for p,label in PREFIX_GROUP:
  if lower.startswith(p):return label
 return 'Другие функции движка'


def readable(name):
 if '__' not in name:return name
 base,suffix=name.split('__',1);m=re.fullmatch(r'([a-z]*)(?:_(\d+))?',suffix)
 if not m or any(c not in TYPE for c in m[1]):return name
 return base+('_with_'+'_and_'.join(TYPE[c] for c in m[1]) if m[1] else '_without_arguments')+('_variant_'+m[2] if m[2] else '')


def split_top(text):
 depth=0; buf=[]; result=[]
 for char in text:
  if char in '([<':depth+=1
  elif char in ')]>':depth-=1
  if char==',' and depth==0:result.append(''.join(buf).strip());buf=[]
  else:buf.append(char)
 if buf:result.append(''.join(buf).strip())
 return result


def cpp_args(signature,cls,call):
 m=re.search(r'\((.*)\)(?:\s*const)?$',signature)
 if not m:return None
 args=[] if m[1] in ('','void') else split_top(m[1]);
 return ([cls+' *'] if call=='t' and cls else [])+args


def normalize_param(name,index):
 if not name:return f'argument_{index}'
 if name=='this':return 'self'
 # Preserve real SDK semantics; merely normalize identifier spelling.
 s=re.sub(r'([A-Z]+)([A-Z][a-z])',r'\1_\2',name)
 s=re.sub(r'([a-z0-9])([A-Z])',r'\1_\2',s).lower()
 return s if re.fullmatch(r'[a-z_]\w*',s) else name


def docs_and_usage():
 # Local source examples only; not generated invocation examples for unknown APIs.
 uses={}
 for f in (ROOT/'lua/bp').rglob('*.lua'):
  if f.name in ('api_game.lua','api_vital.lua','known.lua','friendly.lua'):continue
  for lineno,line in enumerate(f.read_text(encoding='utf-8').splitlines(),1):
   if line.lstrip().startswith('--'):continue
   for name in re.findall(r'\b(bp\.(?:game|vital)\.(?:\w+\.)?\w+)\s*\(',line):
    arr=uses.setdefault(name,[])
    if len(arr)<2:arr.append({'source':str(f.relative_to(ROOT)).replace('\\','/'),'line':lineno,'code':line.strip()[:300]})
 return uses


def native_records(module):
 import csv
 f=ROOT/'lua/bp'/f'api_{module}.lua';cls=None;scope=False
 candidates=[]
 for n,line in enumerate(f.read_text(encoding='utf-8').splitlines(),1):
  if line.strip()=='classes = {':scope=True;continue
  if scope and (m:=CLASS.match(line)):cls=m[1];continue
  if not (m:=ROW.match(line)):continue
  name,export,call,sig=m.groups();candidates.append((cls,name,export,call,sig,str(f.relative_to(ROOT)).replace('\\','/'),n,None))
 # known.lua entries already merged into globals by init.lua at runtime.
 f=ROOT/'lua/bp/known.lua';cur=None
 for n,line in enumerate(f.read_text(encoding='utf-8').splitlines(),1):
  if line.startswith('-- t_entity'):break
  if m:=re.search(r'\["(game|vital)\.dll"\]',line):cur=m[1]
  if cur==module and (m:=KNOWN.match(line)):
   name,export,call,sig,comment=m.groups();candidates.append((None,name,export,call,sig,'lua/bp/known.lua',n,comment or ''))
 # Same availability/collision behaviour as friendly.native_aliases().
 occupancy={}; aliases={}
 for cls,name,*_ in candidates:occupancy.setdefault(cls,set()).add(name)
 for cls,name,*_ in sorted(candidates,key=lambda x:(x[0] or '',x[1])):
  alias=readable(name)
  if alias!=name and alias not in occupancy[cls] and alias not in aliases.setdefault(cls,{}):aliases[cls][alias]=name
 actual={(cls,name):alias for cls,items in aliases.items() for alias,name in items.items()}
 return candidates,actual


def sdk_type_match(lua_type,cpp_type,is_return=False):
 if not cpp_type:return False
 if any(c in cpp_type for c in '*&['):
  return lua_type=='pointer' or (not is_return and lua_type=='string' and cpp_type=='char *')
 basic={'int':'integer','long':'integer','short':'integer','unsigned short':'integer','char':'integer','signed char':'integer','unsigned char':'integer','unsigned int':'unsigned_integer','unsigned long':'unsigned_integer','bool':'boolean','float':'float','double':'double','int64':'integer64','uint64':'integer64','wchar_t':'integer'}
 if is_return:basic.update({'short':'short_integer','unsigned short':'unsigned_short','char':'byte','signed char':'byte','unsigned char':'unsigned_byte','wchar_t':'unsigned_short','void':'void'})
 return basic.get(cpp_type)==lua_type

def native_entries(module,sdk,uses,rows):
 records,aliases=native_records(module);result=[]
 for cls,name,export,call,sig,source,line,comment in records:
  prefix=f'bp.{module}'+(f'.{cls}' if cls else '')
  public_name=prefix+'.'+aliases.get((cls,name),name);legacy=prefix+'.'+name
  args,ret=sig.split('>');row=rows.get(export,{});native=sdk.get(export);cpp=cpp_args(row.get('signature',''),cls,call)
  # The SDK ABI is metadata tied to its exact DLL/PDB. Do not equate that to
  # proof that a Steam runtime call has been exercised.
  exact=bool(native and len(native['parameters'])==len(args) and CONV[call]==native['calling_convention'])
  params=[];used_names=set()
  for i,t in enumerate(args):
   p=native['parameters'][i] if exact else {};original=p.get('name')
   pn='self' if call=='t' and i==0 else normalize_param(original,i+1-(call=='t'))
   if pn in used_names:pn+=f'_{i+1}'
   used_names.add(pn)
   params.append({'name':pn,'type':TYPE.get(t,t),'cpp_type':p.get('type') or (cpp[i] if cpp and i<len(cpp) else None),'sdk_name':original})
  base_name=name.split('__',1)[0]; g=group(base_name,cls)
  evidence=[{'source':source,'line':line}];
  if exact:evidence.append({'source':f'SDK {module}.pdb (PE GUID+Age verified)'})
  meaning=KNOWN_MEANING.get(name) if source.endswith('known.lua') else None
  if not meaning and base_name in NATIVE_MEANING:
   meaning,path=NATIVE_MEANING[base_name];evidence.append({'source':path})
  examples=uses.get(legacy,[]) or uses.get(public_name,[])
  if meaning:description=meaning;status='documented_source'
  elif examples:description=f'Нативная функция области «{g}», используется в приведённом коде BP-Lua. Назначение всех параметров отдельно не проверено.';status='used_in_source'
  elif exact:description=f'Нативная функция области «{g}». Имена и типы параметров получены из точно совпавших символов SDK; игровое поведение не проверено.';status='sdk_signature'
  else:description=f'Нативная функция области «{g}». Lua ABI извлечён из экспортной C++-сигнатуры, имена параметров/игровое поведение требуют проверки.';status='generated_signature'
  sdk_type_agrees=(all(sdk_type_match(p['type'],p['cpp_type']) for p in params) and sdk_type_match(TYPE.get(ret,ret),native.get('return_type'),True)) if exact else None
  if sdk_type_agrees is False:
   status='abi_review_required';description+=' Внимание: SDK-типы отличаются от текущего Lua ABI. Прежде чем использовать, необходимо сверить конкретную Steam/SDK сборку и проверить нативный вызов.'
  result.append({'name':public_name,'legacy_name':legacy,'display_name':base_name,'category':g,'level':'advanced','parameters':params,'returns':TYPE.get(ret,ret),
    'signature':f'{public_name}('+', '.join(p['name']+': '+p['type'] for p in params)+') -> '+TYPE.get(ret,ret),
    'cpp_signature':row.get('signature') if export.startswith('?') else None,'cpp_return_type':native.get('return_type') if exact else None,'calling_convention':CONV[call],
    'export':export,'dll':module+'.dll','description':description,'status':status,'callable':True,'sdk_exact_signature':exact,
    'sdk_named_parameters':bool(exact and all(p.get('name') for p in native['parameters'])),'sdk_abi_type_match':sdk_type_agrees,'source':source,'line':line,'evidence':evidence,'examples':examples,
    'verified_runtime':False})
 return result


def discovered_entries(module,rows,sdk,available):
 result=[];excluded=[];data=[]
 for export,row in rows.items():
  if row['kind']!='func':
   data.append({'export':export,'dll':module+'.dll','kind':row['kind'],'cpp_signature':row['signature'],'callable':False,'status':'data_not_function'});continue
  if export in available:continue
  symbol=export[1:].split('@',1)[0] if export.startswith('?') else export
  if export.startswith('??'):
   excluded.append({'export':export,'dll':module+'.dll','cpp_signature':row['signature'],'description':'Специальный C++-символ (конструктор, деструктор или оператор), не предназначен для прямого Lua-вызова.','callable':False,'status':'excluded_cpp_special'});continue
  dbg=sdk.get(export);params=[] if not dbg else [{'name':normalize_param(p.get('name'),i+1),'cpp_type':p.get('type'),'type':p.get('type'),'sdk_name':p.get('name')} for i,p in enumerate(dbg['parameters'])]
  variadic='...' in row['signature']
  g=group(symbol,row['class'] or None);meaning,ref=DISCOVERED_MEANING.get(symbol,(None,None))
  reason='C++ variadic ABI не поддерживается прямым Lua-вызовом.' if variadic else ('Нативный экспорт не имеет типизированного биндинга BP-Lua. SDK PDB подтверждает сигнатуру, но необходимы проверка назначения и тест безопасной обёртки.' if dbg else 'Нативный экспорт не имеет типизированного биндинга BP-Lua. Точная сигнатура не подтверждена.')
  result.append({'name':module+'.dll!'+symbol,'display_name':symbol,'category':g,'level':'discovered','export':export,'dll':module+'.dll',
   'description':(meaning+' ' if meaning else '')+reason,'signature':symbol+'('+', '.join(p['name']+': '+str(p['cpp_type'] or '?') for p in params)+') -> '+str(dbg.get('return_type') or '?') if dbg else None,
   'parameters':params,'returns':dbg.get('return_type') if dbg else None,'cpp_signature':row['signature'] if export.startswith('?') else None,'status':'unsupported_variadic' if variadic else ('sdk_signature_unbound' if dbg else 'unverified_discovery'),
   'callable':False,'verified_runtime':False,'sdk_exact_signature':bool(dbg),'source':ref or f'docs/reverse/{module}.dll.exports.csv','evidence':[{'source':ref}] if ref else []})
 return result,excluded,data


# Source-confirmed meanings for every additional friendly alias.
FRIENDLY_PUBLIC={
 'bp.player.get_experience':('', 'Возвращает таблицу из 29 значений опыта персонажа.'),
 'bp.player.get_weapon_sid':('', 'SID предмета в руках игрока; 0 означает, что ничего не выбрано.'),
 'bp.player.get_aim_target':('', 'Возвращает указатель на сущность под прицелом или nil.'),
 'bp.player.get_skill':('skill_name_or_index','Возвращает значение навыка по номеру или имени из bp.player.SKILL.'),
 'bp.entity.get_type':('entity','Возвращает 4-символьный класс сущности (FourCC).'),
 'bp.entity.get_type_id':('entity','Возвращает числовое значение FourCC класса сущности.'),
 'bp.entity.get_state':('entity','Возвращает числовой код текущего состояния сущности.'),
 'bp.entity.get_location':('entity','Идентификатор игровой локации сущности; для юнита учитывается его исходная локация, иначе текущая точка.'),
 'bp.entity.is_dead':('entity','Проверяет состояние уничтожения/смерти сущности.'),
 'bp.entity.find_nearest':('type_fourcc, origin, max_distance?, filter?','Находит ближайшую сущность выбранного типа к объекту/точке с учётом радиуса и пользовательского фильтра; возвращает сущность и расстояние.'),
 'bp.vehicle.get_name':('vehicle','Возвращает имя транспортного средства из SID ресурса.'),
 'bp.vehicle.is_armed':('vehicle','Проверяет флаг вооружённого транспорта; код отличает автомобили от других классов техники.'),
 'bp.car.get_driver':('car','Возвращает указатель на водителя автомобиля или nil.'),
 'bp.car.get_velocity':('car','Возвращает компоненты скорости автомобиля в см/с; при отсутствии физического тела — нулевой вектор.'),
 'bp.car.get_owner_side':('car','Возвращает идентификатор фракции машины и её водителя.'),
 'bp.car.get_key_sid':('car','Возвращает SID ключа автомобиля.'),
 'bp.car.is_occupied':('car','Проверяет, находится ли в автомобиле живой NPC, водитель или пассажир.'),
 'bp.car.is_locked':('car, owner?','Проверяет, считается ли автомобиль запертым или требующим ключ. Состояния «занят» и «уничтожен» не считаются замком.'),
 'bp.car.find_nearest':('max_distance?','Ищет ближайший неповреждённый окончательно автомобиль относительно игрока, с необязательным радиусом в игровых единицах.'),
 'bp.inventory.get_money':('owner?','Возвращает деньги выбранного владельца; по умолчанию игрока.'),
 'bp.inventory.get_item_mass':('item_sid','Возвращает массу экземпляра предмета по SID.'),
 'bp.inventory.get_item_info':('item_sid','Возвращает таблицу отображаемых параметров предмета с именем, ключом, значением и индексом.'),
 'bp.inventory.use_item':('item_sid, owner?','Применяет предмет у указанного владельца; для экипируемых предметов игрока выбирает активный предмет.'),
 'bp.time.get_days_in_month':('month','Возвращает число дней в игровом месяце по его номеру.'),
 'bp.map.get_target':('', 'Возвращает координаты X/Z текущей цели компаса или nil.'),
 'bp.map.get_markers':('', 'Возвращает отсортированный по ключу список пользовательских отметок карты.'),
 'bp.dialog.is_line_visible':('', 'Проверяет, показана ли реплика пользовательского диалога.'),
 'bp.dialog.are_choices_visible':('', 'Проверяет, показаны ли варианты ответа пользовательского диалога.'),
 'bp.missions.get_active_point':('', 'Возвращает точку активной подзадачи/миссии мода или nil.'),
 'bp.missions.add_custom':('key, options','Добавляет собственное задание с заголовком, текстом, координатами X/Z и возможностью отслеживания; сохраняет состояние.'),
 'bp.missions.update_custom':('key, options','Завершает текущий шаг задания мода и устанавливает следующий текст/точку; при отсутствии задания создаёт его.'),
 'bp.missions.remove_custom':('key, message?','Удаляет задание мода по ключу и при необходимости показывает сообщение.'),
 'bp.journal.get_speakers':('max_count?','Возвращает список персонажей с записями в журнале, отсортированный по числу записей.'),
 'bp.side.set_rank':('side_id, units','Устанавливает отношение к фракции 0–15 в игровых единицах; ограничивает значение возможным диапазоном.'),
 'bp.side.change_rank':('side_id, units, quiet?','Изменяет отношение к фракции на указанное число единиц; quiet отключает значок изменения отношений.'),
 'bp.side.get_entity_side':('entity','Возвращает идентификатор фракции игровой сущности.'),
 'bp.side.get_all':('', 'Возвращает таблицу отношений ко всем известным фракциям по идентификаторам.'),
 'bp.npc.get_state':('npc','Возвращает числовой код состояния NPC.'),
 'bp.npc.get_alert':('npc','Возвращает числовой уровень тревоги NPC.'),
 'bp.npc.is_following':('npc','Проверяет наличие сущности в списке попутчиков, управляемых BP-Lua.'),
 'bp.texture.read_image':('texture','Читает пиксели текстуры игры (уровень 0) в ImageData.'),
 'bp.texture.write_image':('texture, image','Заменяет изображение текстуры через ImageData или файл изображения, доступный загрузчику мода.'),
 'bp.texture.restore_original':('texture','Восстанавливает оригинальную текстуру, если она найдена.'),
 'bp.sid.get_record':('sid','Возвращает адрес игровой записи SID или nil.'),
 'bp.sid.get_parent':('sid','Возвращает SID родительской записи или nil.'),
 'bp.taxi.get_points':('', 'Возвращает список доступных точек такси с SMID, координатами, ценой и расстоянием до игрока (если он доступен).'),
 'bp.taxi.travel_to':('destination_smid','Передаёт игре выбранную точку поездки такси и закрывает окно выбора. Игра выполняет саму поездку.'),
 'bp.taxi.cancel_trip':('', 'Отменяет выбор поездки такси.')
}

def friendly_extras(known_public):
 # More public aliases already shipped by friendly.lua; reflect actual names and
 # source declarations. Semantics remain marked unknown where not documented.
 path=ROOT/'lua/bp/friendly.lua';text=path.read_text(encoding='utf-8');alias_text=text[text.index('local aliases = {'):text.index('local types =')]
 result=[]
 for m in re.finditer(r'\b(\w+)\s*=\s*\{([^{}]*)\}',alias_text,re.S):
  module,body=m.groups();f=ROOT/'lua/bp'/f'{module}.lua'
  if not f.exists():continue
  lines=f.read_text(encoding='utf-8').splitlines()
  for new,old in re.findall(r'(\w+)\s*=\s*"(\w+)"',body):
   name=f'bp.{module}.{new}'
   if name in known_public:continue
   pattern=re.compile(r'\bfunction\s+\w+\.'+re.escape(old)+r'\s*\(([^)]*)\)')
   found=next(((i,m) for i,l in enumerate(lines,1) if (m:=pattern.search(l))),None)
   if not found:continue
   lineno,m=found;args=m[1].strip();comment=lines[lineno-2].strip() if lineno>1 else '';comment=comment[2:].strip() if comment.startswith('--') else ''
   details=FRIENDLY_PUBLIC.get(name)
   if details:args,description=details
   else:description=comment if comment and len(comment)<280 else f'Публичный Lua-псевдоним {old} в модуле bp.{module}; подробное назначение уточняется по исходнику.'
   result.append({'name':name,'legacy_name':f'bp.{module}.{old}','signature':f'{name}({args})','category':module,'description':description,'status':'documented_source' if details or comment else 'lua_alias_source','callable':True,'verified_runtime':False,'source':str(f.relative_to(ROOT)).replace('\\','/'),'line':lineno})
 return result


def attach_runtime_evidence(entries):
 # A callable symbol / valid signature is not evidence that a call executed.
 # verified_runtime remains conservative: actual game only. Sandbox/mock use
 # verification_scopes and runtime_evidence for precise, narrower test coverage.
 path=ROOT/'docs/core/api-runtime-evidence.json'
 records=json.loads(path.read_text(encoding='utf-8'))['records'] if path.exists() else []
 scopes=('actual_game','sandbox','native_test')
 by_name={}
 for record in records:
  assert record['verification_scope'] in scopes
  by_name.setdefault(record['name'],[]).append(record)
 matched=set()
 for entry in entries:
  names={entry['name'],entry.get('legacy_name')}
  evidence=[record for record in records if record['name'] in names]
  matched.update(record['name'] for record in evidence)
  entry['verification_scopes']=[scope for scope in scopes if any(x['verification_scope']==scope for x in evidence)]
  entry['runtime_evidence']=evidence
  entry['verified_runtime']='actual_game' in entry['verification_scopes']
 return [record for record in records if record['name'] not in matched]


if __name__=='__main__':
 import csv
 metadata_file=ROOT/'docs/core/sdk-api-metadata.json'
 metadata=json.loads(metadata_file.read_text(encoding='utf-8')) if metadata_file.exists() else {'modules':{}}
 uses=docs_and_usage()
 public=[{'name':name,'signature':f'{name}({args})','description':description,'category':name.split('.')[1] if name.startswith('bp.') and name.count('.')>1 else name.split('.')[0],'status':'public_helper','callable':True,'verified_runtime':False} for name,args,description in PUBLIC]
 public += friendly_extras({x['name'] for x in public})
 advanced=[];discovered=[];excluded=[];data=[]
 for module in ('game','vital'):
  debug=metadata['modules'].get(module,{}).get('functions',{})
  rows={r['mangled']:r for r in csv.DictReader((ROOT/f'docs/reverse/{module}.dll.exports.csv').open(encoding='utf-8-sig'))}
  natives=native_entries(module,debug,uses,rows);advanced+=natives
  d,e,n=discovered_entries(module,rows,debug,{x['export'] for x in natives});discovered+=d;excluded+=e;data+=n
 # Non-exported research entry: Godot reconstructs original cutscene logic, but
 # this discovery must not produce an autocomplete/native code pointer.
 discovered.append({'name':'game.dll!internal_cutscene_dispatch','display_name':'Внутренний запуск кат-сцены','category':'Миссии и сценарии','description':'Исследована внутренняя функция запуска кат-сцен; не экспортирована, нестандартные регистровые аргументы, требуется загрузка SMID и проверка версии. Не является доступным BP-Lua API.','status':'research_internal','callable':False,'verified_runtime':False,'dll':'game.dll','source':'docs/reverse/reverse-notes.md:171–180','signature':None,'parameters':[]})
 # Preserve separately documented helpers whose API cannot be inferred from native exports.
 curated=json.loads((ROOT/'docs/core/api-curated.json').read_text(encoding='utf-8'))
 public+=curated['public'];advanced+=curated['advanced']
 for e in public+advanced:
  if e['name'] in curated['overrides']:e.update(curated['overrides'][e['name']])
 for a in (public,advanced):
  names=[x['name'] for x in a];assert len(names)==len(set(names)), 'duplicate Lua catalog names'
 assert all(x['callable'] is False for x in discovered+excluded+data)
 unmatched_evidence=attach_runtime_evidence(public+advanced)
 counts={'public':len(public),'advanced':len(advanced),'sdk_exact_callable':sum(bool(x.get('sdk_exact_signature')) for x in advanced),'sdk_named_callable':sum(bool(x.get('sdk_named_parameters')) for x in advanced),'sdk_abi_type_match':sum(x.get('sdk_abi_type_match') is True for x in advanced),'sdk_abi_review_required':sum(x.get('sdk_abi_type_match') is False for x in advanced),'discovered':len(discovered),'excluded':len(excluded),'non_callable_data':len(data)}
 actual={'schema_version':2,'lua_version':'5.4.7','public':public,'advanced':advanced,'discovered':discovered,'excluded':excluded,'non_callable_data':data,'counts':counts,
  'sdk_metadata':{mod:{k:v for k,v in spec.items() if k!='functions'} for mod,spec in metadata['modules'].items()},
  'additional_runtime_evidence':unmatched_evidence}
 target=ROOT/'docs/core/api-catalog.json';target.write_text(json.dumps(actual,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
 print(counts,target)
