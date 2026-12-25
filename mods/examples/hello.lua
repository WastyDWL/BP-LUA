-- Минимальный мод: консольная команда и событие кадра.
-- Скопируйте файл в bp-lua/mods/, в игре: HELLO мир
console.register("HELLO", function(args, argv)
    console.print(("Привет, %s! (аргументов: %d)\n"):format(args ~= "" and args or "мир", #argv))
end, "приветствие")

local timer = 0
events.on("frame", function(dt)
    timer = timer + dt
    if timer >= 30 then
        timer = 0
        log.info("прошло 30 секунд, кадров всего: " .. time.frame())
    end
end)
