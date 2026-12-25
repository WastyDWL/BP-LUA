-- Прямой вызов нативной функции без сгенерированного API: native.call(адрес, соглашение, подпись, ...)
-- Здесь: vital.dll!kmGetKeyState(int,int) -> float. Подпись "ii>f" = два int на входе, float на выходе.
console.register("KEYSTATE", function(args, argv)
    local code = math.tointeger(tonumber(argv[1] or "")) or 0
    local addr = module.proc("vital.dll", "?kmGetKeyState@@YAMHH@Z")
    if not addr then console.print("kmGetKeyState не найдена\n"); return end
    console.print(("kmGetKeyState(%d, 0) = %s\n"):format(code, tostring(native.cdecl(addr, "ii>f", code, 0))))
end, "состояние игровой клавиши по коду")
