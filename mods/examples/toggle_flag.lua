-- Горячая клавиша переключает экспортированный флаг game.dll (по имени «без крови»; поведение не проверялось).
-- Показывает: bp.game.data.* даёт адрес переменной, mem.read/mem.write работают с ней.
events.on("frame", function()
    if input.pressed(input.VK.F6) then
        local addr = bp.game.data.bGameNoBlood
        local v = mem.read(addr, "i32")
        mem.write(addr, "i32", v == 0 and 1 or 0)
        console.print(("bGameNoBlood: %d -> %d\n"):format(v, v == 0 and 1 or 0))
    end
end)
