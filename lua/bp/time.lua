-- Игровое время (vital.dll!tdm*: менеджер времени суток). Переменные — в данных vital.dll (база меняется,
-- поэтому адрес = module.base("vital.dll") + смещение):
--   +0xADAFF0 f32 доля текущей минуты, +0xADAFF4 час (0..23), +0xADAFF8 минута, +0xADAFFC день,
--   +0xADB000 месяц (1..12), +0xADB004 год; +0xAD114 — дней в месяце (i32[13], индекс — месяц).
-- tdmSetTime(час, минута), tdmSetDate(день, месяц, год) — так время ставит сама игра.
--
--   local h, m, d, mo, y = bp.time.get()
--   bp.time.add_hours(8)            -- промотать 8 часов (с переходом дня, месяца, года)
local T = {}
T.RVA = { frac = 0xADAFF0, hour = 0xADAFF4, minute = 0xADAFF8, day = 0xADAFFC, month = 0xADB000, year = 0xADB004,
          month_days = 0xAD114 }

local function base() return module.base("vital.dll") end

function T.get()
    local b = base()
    return mem.read(b + T.RVA.hour, "i32"), mem.read(b + T.RVA.minute, "i32"), mem.read(b + T.RVA.day, "i32"),
           mem.read(b + T.RVA.month, "i32"), mem.read(b + T.RVA.year, "i32")
end

function T.set(hour, minute) bp.vital.tdmSetTime(hour, minute or 0) end
function T.set_date(day, month, year) bp.vital.tdmSetDate(day, month, year) end

function T.month_days(month) return mem.read(base() + T.RVA.month_days + month * 4, "i32") end

function T.add_minutes(n)
    local h, m, d, mo, y = T.get()
    local total = h * 60 + m + math.floor(n)
    local days = total // (24 * 60)
    total = total % (24 * 60)
    while days > 0 do
        d = d + 1
        if d > T.month_days(mo) then
            d, mo = 1, mo + 1
            if mo > 12 then mo, y = 1, y + 1 end
        end
        days = days - 1
    end
    T.set_date(d, mo, y)
    T.set(total // 60, total % 60)
end
function T.add_hours(n) T.add_minutes(n * 60) end

return T
