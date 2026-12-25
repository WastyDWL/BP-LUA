-- Консольная команда ADDMONEY <сумма>. Поле «деньги» (+0x1014C) сверено с кодом gameChangeAmountOfMoney.
-- Игрок доступен, когда загружен уровень.
console.register("ADDMONEY", function(args, argv)
    local n = tonumber(argv[1])
    if not n then console.print("использование: ADDMONEY <сумма>\n"); return end
    local ok, err = pcall(bp.player.add_money, math.tointeger(n) or 0)
    console.print(ok and ("деньги: %d\n"):format(bp.player.money()) or ("[bp-lua] " .. tostring(err) .. "\n"))
end, "добавить деньги")
