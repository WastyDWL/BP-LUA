-- BP-LUA Cutscene Viewer: native Xenus scenes exported by VITAL FilmMaker.
-- User scene files are installed separately; only registered packages appear.
local bp = require("bp")
if bp.netgame and bp.netgame.singleplayer_only("cutscene_viewer") then return end

local g, fs = love.graphics, love.filesystem
local OPEN_KEY = "kp-"
local menu, pending, playing, selected, first = false, nil, nil, 1, 1
local entries, status, rows, rect = {}, "", {}, {}
local tab,library="rf2",{rf2={},avi={}}
local status_error = false
local fonts = {}
local owned_capture = false
local last_frame = -1
local function info(msg) log.info("[cutscene_viewer] " .. msg) end
local function warning(msg) log.warn("[cutscene_viewer] " .. msg) end
local function fail(msg)
    status = msg
    status_error = true
    warning(msg)
end

-- Validated against the game.dll and verender2.dll SDK/Steam code. Refuse
-- unknown builds instead of assuming native renderer offsets are portable.
local function native_state()
    local ok, state = pcall(function()
        local game, render = module.base("game.dll"), module.base("verender2.dll")
        if not game or game == 0 or not render or render == 0 then return nil end
        local manager = mem.read(game + 0x7F5A1C, "ptr")
        if not manager or manager == 0 then return nil end
        local vt = mem.read(manager, "ptr")
        if not vt or vt == 0 then return nil end
        if mem.read(vt + 0x10, "ptr") ~= render + 0x32620 or
           mem.read(vt + 0x14, "ptr") ~= render + 0x32C50 then return nil end
        return {
            active = mem.read(manager + 0x20, "u8") ~= 0,
            frame = mem.read(manager + 0x10, "f32"),
            smid = mem.read(manager + 0x0C, "u16"),
            story = mem.read(game + bp.known.scenary.step, "i32"),
        }
    end)
    return ok and state or nil
end

local function is_game()
    return bp.in_game() and ui.gameplay()
end
local function get_game_dir()
    return g.getGameDirectory()
end
local function read_small(path, limit)
    local inf = fs.getInfo(path, "file")
    if not inf or inf.size > limit then return nil end
    return fs.read(path)
end
local function ini_value(text, key)
    for line in text:gmatch("[^\r\n]+") do
        local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k and k:lower() == key:lower() then return v end
    end
end
local function is_file(path)
    local t = fs.getInfo(path, "file")
    return t and t.size > 0
end

-- Native WMV3 AVI library. Only the dedicated folder is scanned; intro movies are untouched.
local avi_folder = "/AVI/BP-LUA/"
local function avi_info(root, name)
    local e = { kind="avi", id=name, folder=name, title=name:gsub("%.[Aa][Vv][Ii]$",""), ready=false }
    if not name:match("^[%w_%. %-]+%.[Aa][Vv][Ii]$") or name:find("..",1,true) or #name>96 then
        e.error="Имя AVI должно быть латиницей, без специальных символов"; return e
    end
    local path=root..avi_folder..name
    local inf=fs.getInfo(path,"file")
    if not inf or inf.size<128 or inf.size>1024*1024*1024 then e.error="AVI отсутствует или больше 1 ГБ";return e end
    e.bytes=inf.size;e.path=path
    local f=io.open(path,"rb")
    if not f then e.error="Не удалось открыть AVI";return e end
    local ok,err=pcall(function()
        local head=f:read(12)
        assert(head and #head==12 and head:sub(1,4)=="RIFF" and head:sub(9,12)=="AVI ","Некорректный AVI / RIFF")
        local length=string.unpack("<I4",head,5)
        assert(length+8<=inf.size,"AVI повреждён или не дописан")
        local chunks=0;local avih,video,audio
        local function walk(start,limit,depth,stream)
            if depth>3 then error("Некорректный AVI") end
            while start+8<=limit do
                chunks=chunks+1;assert(chunks<=512,"Слишком сложный заголовок AVI")
                assert(f:seek("set",start))
                local h=f:read(8);assert(h and #h==8,"Усечённый AVI")
                local tag=h:sub(1,4);local len=string.unpack("<I4",h,5)
                local data=start+8;local ending=data+len
                assert(ending<=limit and ending<=inf.size,"Неверный размер блока AVI")
                if tag=="LIST" and len>=4 then
                    local typ=f:read(4)
                    if typ=="hdrl" then walk(data+4,ending,depth+1,nil)
                    elseif typ=="strl" then
                        local desc={};walk(data+4,ending,depth+1,desc)
                        if desc.kind=="vids" then assert(not video,"Несколько видеодорожек не поддерживаются");video=desc
                        elseif desc.kind=="auds" then assert(not audio,"Несколько аудиодорожек не поддерживаются");audio=desc end
                    elseif typ=="movi" then break end
                elseif tag=="avih" and len>=40 then avih=f:read(40)
                elseif tag=="strh" and stream and len>=40 then
                    local h2=f:read(40);stream.kind=h2:sub(1,4);stream.fourcc=h2:sub(5,8)
                    stream.scale,stream.rate=string.unpack("<I4I4",h2,21)
                    stream.frames=string.unpack("<I4",h2,33)
                elseif tag=="strf" and stream and len>=16 then stream.fmt=f:read(math.min(len,56)) end
                start=ending+(len%2)
            end
        end
        walk(12,length+8,0,nil)
        assert(avih and video and video.fmt and #video.fmt>=20,"Нет видеодорожки")
        e.width,e.height=string.unpack("<I4I4",avih,33)
        assert(video.fourcc=="WMV3" and video.fmt:sub(17,20)=="WMV3","Требуется AVI с кодеком WMV3")
        assert(video.scale>0 and video.rate>0 and video.frames>0,"Неверные FPS или длительность")
        e.fps=video.rate/video.scale;e.duration=video.frames/e.fps
        assert(math.abs(e.fps-25)<0.001 and ((e.width==800 and e.height==600) or (e.width==640 and e.height==480)),"Экспортируйте Xenus AVI 800×600 или 640×480 / 25 FPS")
        assert(e.duration<=3600,"Длительность AVI больше часа")
        e.audio=audio~=nil
        if audio then
            assert(audio.fmt and #audio.fmt>=16,"Неполный заголовок аудио")
            local fmt,channels,rate=string.unpack("<I2I2I4",audio.fmt)
            local bits=string.unpack("<I2",audio.fmt,15)
            assert(fmt==1 and bits==16 and (channels==1 or channels==2) and (rate==44100 or rate==48000),"Требуется PCM 16 бит, 44,1/48 кГц")
        end
        e.ready=true
    end)
    f:close()
    if not ok then e.error=tostring(err):gsub("^.-:%d+: ","") end
    return e
end
local function player_api()
    local x,d=module.base("Xenus.exe"),module.base("DX8RENDER.DLL")
    assert(x and d and x~=0 and d~=0,"Нативный AVI-плеер недоступен")
    local p=mem.read(x+0x7a5e8,"ptr");assert(p and p~=0,"Нативный AVI-плеер не инициализирован")
    local vt=mem.read(p,"ptr");assert(vt==d+0x91a28,"Эта сборка Xenus пока не поддерживает AVI")
    local offsets={[0x0c]=0x48fc0,[0x14]=0x494f0,[0x18]=0x49890,[0x1c]=0x49b10,[0x20]=0x49b60}
    for k,v in pairs(offsets) do assert(mem.read(vt+k,"ptr")==d+v,"Неподдерживаемая версия видеоплеера") end
    local vp={p=p}
    for k,s in pairs({[0x0c]="p>u",[0x14]="ps>b",[0x18]="p>v",[0x1c]="p>i",[0x20]="p>i"}) do
        vp[k]=native.fn(mem.read(vt+k,"ptr"),"stdcall",s)
    end
    return vp
end
local drawbuf,outdev,desc=nil,nil,nil
local native_cache={}
local function com(obj,index,sig)
    local vt=mem.read(obj,"ptr");assert(vt and vt~=0,"Недоступен объект Direct3D")
    local addr=mem.read(vt+index*4,"ptr");assert(addr and addr~=0,"Недоступен метод Direct3D")
    local key=tostring(addr)..":"..sig
    if not native_cache[key] then native_cache[key]=native.fn(addr,"stdcall",sig) end
    return native_cache[key]
end
local active_avi,loading_avi,owned_pause
local function health_snapshot()
    local ok,v=pcall(function() return table.concat(bp.player.body_hp(),",") end)
    return ok and v or "unavailable"
end
local function dialog_present()
    return ui.screen()=="loading" or (hud and hud.screen_bits and hud.screen_bits()~=0)
end
local function freeze_world()
    local old=bp.vital.stGetPause()
    assert(old==0,"Мир уже находится на паузе или загружается")
    local address=bp.addr("vital.dll","stSetPause")
    assert(address and address~=0,"Функция паузы недоступна")
    local set=native.fn(address,"cdecl","ii>v")
    owned_pause={before=old,set=set,health=health_snapshot(),frames=0}
    set(old|2,0)
    assert(bp.vital.stGetPause()==(old|2),"Движок не подтвердил паузу")
    love.draw_in_menus=true
    info("AVI world paused mask="..bp.vital.stGetPause().." health="..owned_pause.health)
end
local function release_world()
    local pause=owned_pause;owned_pause=nil
    love.draw_in_menus=nil
    if not pause then return end
    local ok,err=pcall(function()
        local current=bp.vital.stGetPause()
        local hp=health_snapshot()
        -- Never clear a pause asserted by a newly opened native dialog.
        if current==(pause.before|2) and bp.in_game() and not dialog_present() then
            pause.set(pause.before,0)
        end
        info(("AVI world restored mask=%d paused_frames=%d health_unchanged=%s"):format(bp.vital.stGetPause(),pause.frames,tostring(hp==pause.health)))
    end)
    if not ok then warning("Не удалось снять собственную паузу: "..tostring(err)) end
end
local function stop_avi(reason)
    local a=active_avi
    active_avi=nil;loading_avi=nil
    if a then
        pcall(a.vp[0x18],a.vp.p)
        info(("AVI %s %s pos=%d draws=%d"):format(reason or "stopped",a.entry.folder,a.lastpos or 0,a.draws or 0))
    end
    release_world()
    if owned_capture then ui.capture(false);ui.cursor(false);owned_capture=false end
end
local function begin_avi(e)
    local checked=avi_info(get_game_dir(),e.folder)
    if not checked.ready then fail(checked.error or "AVI недоступен");return end
    if not is_game() or (ui.captured() and not owned_capture) then fail("Сейчас нельзя начать просмотр AVI");return end
    local ns=native_state()
    if not ns or ns.active or (ns.story~=0 and ns.story~=4) then fail("Сейчас нельзя начать просмотр AVI");return end
    local ok,err=pcall(function()
        local vp=player_api()
        assert(vp[0x0c](vp.p)==0,"Нативный видеоплеер занят")
        if not owned_capture then ui.capture(true);owned_capture=true end
        ui.cursor(false)
        freeze_world()
        loading_avi={vp=vp,entry=checked,started=love.timer.getTime(),drawn=false}
        menu=false;rows,rect={},{}
        info("AVI preparing="..checked.folder)
    end)
    if not ok then stop_avi("failed");fail(tostring(err)) end
end
local function update_loading()
    local a=loading_avi
    if not a then return end
    if not bp.in_game() or dialog_present() or bp.vital.stGetPause()~=2 then stop_avi("game dialog");return end
    if not a.drawn or love.timer.getTime()-a.started<0.15 then return end
    local ok,err=pcall(function()
        loading_avi=nil
        active_avi={vp=a.vp,entry=a.entry,lastpos=0,draws=0,started=love.timer.getTime(),lastadvance=love.timer.getTime()}
        assert(a.vp[0x14](a.vp.p,"AVI\\BP-LUA\\"..a.entry.folder),"Xenus не смог открыть AVI (проверьте DISABLEAVIPLAYER=0)")
        local d=a.vp[0x1c](a.vp.p)
        active_avi.duration=d>0 and d or math.floor(a.entry.duration*1000)
        info(("AVI started=%s duration=%d paused=%s"):format(a.entry.folder,active_avi.duration,tostring(bp.paused())))
    end)
    if not ok then stop_avi("failed");fail(tostring(err)) end
end
local function update_avi()
    local a=active_avi
    if not a then return end
    if not bp.in_game() or dialog_present() or bp.vital.stGetPause()~=2 then stop_avi("game dialog");return end
    if owned_pause then owned_pause.frames=owned_pause.frames+1 end
    local ok,err=pcall(function()
        local state=a.vp[0x0c](a.vp.p)
        if state~=1 then stop_avi("completed");return end
        local pos=a.vp[0x20](a.vp.p);local now=love.timer.getTime()
        if pos>a.lastpos then a.lastpos=pos;a.lastadvance=now end
        if pos>=a.duration or (pos>=a.duration-100 and now-a.started>=a.duration/1000+0.15) then stop_avi("completed");return end
        if now-a.lastadvance>10 or now-a.started>a.duration/1000+3 then stop_avi("timeout");fail("Видеоплеер не завершил просмотр") end
    end)
    if not ok then stop_avi("failed");fail(tostring(err)) end
end
local function draw_avi()
    local a=active_avi
    if not a then return end
    local sw,sh=g.getDimensions();g.setColor(0,0,0,1);g.rectangle("fill",0,0,sw,sh);g.reset()
    local tex=mem.read(a.vp.p+0x40,"ptr")
    if not tex or tex==0 then return end
    drawbuf=drawbuf or mem.alloc(6*28);outdev=outdev or mem.alloc(4);desc=desc or mem.alloc(32)
    mem.write(outdev,"ptr",0)
    assert(com(tex,3,"pp>i")(tex,outdev)>=0,"Не получить устройство видео")
    local dev=mem.read(outdev,"ptr");assert(dev and dev~=0,"Нет устройства видео")
    local setTexture,setState,setStage
    local ok,err=pcall(function()
        assert(com(tex,17,"pup>i")(tex,0,desc)>=0,"Не получить размер видеотекстуры")
        local tw,th=mem.read(desc+24,"u32"),mem.read(desc+28,"u32")
        assert(tw>0 and th>0 and tw<8192 and th<8192,"Неверная видеотекстура")
        local vw,vh=a.entry.width,a.entry.height
        local scale=math.min(sw/vw,sh/vh)
        local w,h=vw*scale,vh*scale;local x,y=(sw-w)/2-0.5,(sh-h)/2-0.5
        local u,v=math.min(tw,vw)/tw,math.min(th,vh)/th
        local function vertex(xx,yy,uu,vv) return string.pack("<ffffI4ff",xx,yy,0,1,0xffffffff,uu,vv) end
        mem.patch(drawbuf,vertex(x,y,0,0)..vertex(x+w,y,u,0)..vertex(x+w,y+h,u,v)..vertex(x,y,0,0)..vertex(x+w,y+h,u,v)..vertex(x,y+h,0,v))
        setTexture=com(dev,65,"pup>i");setState=com(dev,57,"puu>i");setStage=com(dev,67,"puuu>i")
        assert(setTexture(dev,0,tex)>=0,"Не привязать видеотекстуру")
        setState(dev,27,0);setStage(dev,0,1,2)
        assert(com(dev,83,"puupu>i")(dev,4,2,drawbuf,28)>=0,"Ошибка вывода видео")
        a.draws=a.draws+1
    end)
    if setStage then pcall(setStage,dev,0,1,4) end
    if setState then pcall(setState,dev,27,1) end
    if setTexture then pcall(setTexture,dev,0,nil) end
    pcall(com(dev,2,"p>u"),dev)
    if not ok then error(err) end
end

local function load_scene(root, folder)
    local id = folder:match("^[Ss][Cc][Ee][Nn][Ee]%-([%w_-]+)$")
    if not id or #id > 48 then return nil end
    local dir = root .. "/RF2/CUTSCENES/" .. folder
    local metadata = read_small(dir .. "/BP-LUA-SCENE.INI", 8192)
    if not metadata then return nil end -- never list original scenes unless registered
    local smid = math.tointeger(tonumber(ini_value(metadata, "SMID")))
    local title = ini_value(metadata, "Title") or folder
    local audio = ini_value(metadata, "Audio")
    local cfg = read_small(dir .. "/CUTSCENE.TXT", 65536)
    local e = { kind="rf2", id = id, folder = folder, title = title, smid = smid, ready = false }
    -- Native TCutSceneManager compares directory prefixes, not whole names.
    -- A custom SCENE-12_EDIT may contaminate the original SCENE-12.
    local folded = folder:upper()
    for _, other in ipairs(fs.getDirectoryItems(root .. "/RF2/CUTSCENES")) do
        local v = other:upper()
        if v ~= folded and v:match("^SCENE%-[%w_-]+$") and
           (v:sub(1, #folded) == folded or folded:sub(1, #v) == v) then
            e.error = "Конфликт имён сцен; импортируйте с уникальным ID"
            return e
        end
    end
    if not smid or smid < 1 or smid >= 16384 then e.error = "Неверный SMID"; return e end
    if not cfg or not is_file(dir .. "/CAMERA.RF2") then e.error = "Нет CUTSCENE.TXT или CAMERA.RF2"; return e end
    local start = math.tointeger(tonumber(ini_value(cfg, "StartFrame")))
    local finish = math.tointeger(tonumber(ini_value(cfg, "EndFrame")))
    local fps = tonumber(ini_value(cfg, "FPS"))
    if not start or not finish or start < 0 or finish <= start or finish > 1000000 or not fps or fps < 1 or fps > 240 then
        e.error = "Неверная длительность/FPS"; return e
    end
    e.start, e.finish, e.fps = start, finish, fps
    e.duration = (finish - start) / fps
    e.audio = is_file(root .. "/SOUNDS/CUTSCENES/" .. id .. ".WAV") or false
    if audio == "1" and not e.audio then e.error = "Не найден WAV"; return e end
    e.actors = 0
    for _, file in ipairs(fs.getDirectoryItems(dir)) do
        local upper = file:upper()
        if upper:match("%.RF2$") and upper ~= "CAMERA.RF2" and upper ~= "EVENTS.RF2" then
            if not is_file(dir .. "/" .. file) then e.error = "Пустая лента актёра"; return e end
            e.actors = e.actors + 1
        end
    end
    e.ready = true
    return e
end
local function set_tab(value)
    tab=value;entries=library[tab]
    selected,first=1,1;rows,rect={},{}
    status_error=false
    status=("%s: %d"):format(tab=="avi" and "Найдено AVI" or "Найдено RF2-сцен",#entries)
end
local function refresh()
    local previous=entries[selected] and entries[selected].folder
    library={rf2={},avi={}}
    local root=get_game_dir()
    if not root or root=="" then set_tab(tab);fail("Папка игры недоступна");return end
    for _,dir in ipairs(fs.getDirectoryItems(root.."/RF2/CUTSCENES")) do
        local e=load_scene(root,dir)
        if e then library.rf2[#library.rf2+1]=e end
    end
    for _,name in ipairs(fs.getDirectoryItems(root..avi_folder)) do
        if name:lower():match("%.avi$") then library.avi[#library.avi+1]=avi_info(root,name) end
    end
    for _,list in pairs(library) do table.sort(list,function(a,b)return a.folder:upper()<b.folder:upper() end) end
    set_tab(tab)
    if previous then for i,e in ipairs(entries) do if e.folder==previous then selected=i;break end end end
    info(("scanned RF2=%d AVI=%d"):format(#library.rf2,#library.avi))
end
local function close()
    menu = false
    pending = nil
    rows,rect = {},{}
    if owned_capture then ui.capture(false);ui.cursor(false);owned_capture=false end
end
local function open()
    if not is_game() or playing or pending or active_avi or loading_avi then return end
    if ui.captured() then return end -- never steal another mod's controls
    local ns = native_state()
    if not ns or ns.active or (ns.story ~= 0 and ns.story ~= 4) then return end
    refresh()
    menu = true
    ui.capture(true); owned_capture = true
    ui.cursor(true)
    info("menu opened")
end
local function loaded(smid)
    local ok, value = pcall(function()
        local base = bp.vital.data.SmPtr
        return base and base ~= 0 and (mem.read(base + smid * 4, "ptr") or 0) ~= 0
    end)
    return ok and value
end
local function choose()
    local e = entries[selected]
    if not e then return end
    if not e.ready then fail(e.error or "Сцена недоступна"); return end
    -- Revalidate files on launch, in case the export was changed.
    local checked=e.kind=="avi" and avi_info(get_game_dir(),e.folder) or load_scene(get_game_dir(),e.folder)
    if not checked or not checked.ready then fail("Файлы сцены изменились; обновите список"); return end
    if checked.kind~="avi" then close() end
    pending = checked
end
local function begin(e)
    local ns = native_state()
    if not is_game() or not ns or ns.active or (ns.story ~= 0 and ns.story ~= 4) then
        fail("Сейчас нельзя запускать кат-сцену"); return
    end
    if not cutscene or not cutscene.available() then fail("Нативный API кат-сцен недоступен"); return end
    if not loaded(e.smid) then
        local ok, err = pcall(bp.game.mapLoadSM, e.smid)
        if not ok or not loaded(e.smid) then
            fail(("Не удалось загрузить клетку %d: %s"):format(e.smid, tostring(err or "SMID отсутствует"))); return
        end
    end
    -- b=-1: do not teleport the player to a mission-specific point.
    -- The unmodified native engine owns camera, actors, events, audio and stop.
    local ok, err = pcall(cutscene.play, e.id, e.smid, -1, 0)
    if not ok then fail("Ошибка проигрывания: " .. tostring(err)); return end
    local state = native_state()
    if not state or not state.active or state.smid ~= e.smid then fail("Движок не подтвердил старт сцены"); return end
    playing, last_frame = e, math.floor(state.frame or 0)
    status = ""
    status_error = false
    info(("started=%s smid=%d frame=%d end=%d"):format(e.id, e.smid, last_frame, e.finish))
end

function love.update()
    if menu and not is_game() then close() end
    if pending then local e=pending;pending=nil;if e.kind=="avi" then begin_avi(e) else begin(e) end end
    if loading_avi then update_loading();return end
    if active_avi then update_avi();return end
    if playing then
        local ns = native_state()
        if ns and ns.active then
            last_frame = math.max(last_frame, math.floor(ns.frame or 0))
        elseif ns then
            local e = playing
            playing = nil
            last_frame = math.max(last_frame, math.floor(ns.frame or 0))
            if last_frame >= e.finish - 1 then
                info(("completed=%s frame=%d end=%d"):format(e.id, last_frame, e.finish))
            else
                info(("stopped=%s frame=%d end=%d"):format(e.id, last_frame, e.finish))
            end
        else
            warning("Статус движка недоступен")
            playing = nil
        end
    end
end

local function move_selection(delta)
    selected = math.max(1, math.min(#entries, selected + delta))
end
function love.keypressed(key, scancode, isrepeat)
    if isrepeat then return end
    if active_avi or loading_avi then if key=="escape" or key==OPEN_KEY then stop_avi("user stop") end;return end
    if key == OPEN_KEY then if menu then close() else open() end; return end
    if not menu then return end
    if key == "escape" then close()
    elseif key == "up" then move_selection(-1)
    elseif key == "down" then move_selection(1)
    elseif key == "pageup" then move_selection(-math.max(1,#rows))
    elseif key == "pagedown" then move_selection(math.max(1,#rows))
    elseif key == "home" then selected = 1
    elseif key == "end" then selected = math.max(1,#entries)
    elseif key == "return" or key == "kpenter" then choose()
    elseif key == "r" then refresh()
    elseif key == "tab" then set_tab(tab=="avi" and "rf2" or "avi") end
end
function love.mousepressed(x,y,button)
    if not menu or button ~= 1 then return end
    for name,value in pairs({rf2="rf2",avi="avi"}) do local r=rect[name];if r and x>=r.x and y>=r.y and x<r.x+r.w and y<r.y+r.h then set_tab(value);return end end
    for _, r in ipairs(rows) do
        if x >= r.x and y >= r.y and x < r.x+r.w and y < r.y+r.h then selected = r.index; return end
    end
    if rect.play and x >= rect.play.x and x < rect.play.x+rect.play.w and y >= rect.play.y and y < rect.play.y+rect.play.h then if entries[selected] and entries[selected].ready then choose() end
    elseif rect.refresh and x >= rect.refresh.x and x <= rect.refresh.x+rect.refresh.w and y >= rect.refresh.y and y <= rect.refresh.y+rect.refresh.h then refresh()
    elseif rect.close and x >= rect.close.x and x < rect.close.x+rect.close.w and y >= rect.close.y and y < rect.close.y+rect.close.h then close()
    elseif rect.closeTop and x >= rect.closeTop.x and x < rect.closeTop.x+rect.closeTop.w and y >= rect.closeTop.y and y < rect.closeTop.y+rect.closeTop.h then close() end
end
function love.wheelmoved(_, y)
    if menu and y~=0 then move_selection(y>0 and -math.max(1,math.floor(y)) or math.max(1,math.floor(-y))) end
end
local function font(size)
    size=math.max(9,math.floor(size+0.5))
    if not fonts[size] then fonts[size] = g.newFont(size) end
    return fonts[size]
end
-- Stable, pixel-aligned layout; the same coordinate system drives rendering and hit tests.
local C = {
    bg={.055,.075,.105,.99}, panel={.075,.102,.136,1}, border={.155,.22,.28,1},
    row={.095,.13,.17,1}, hover={.13,.19,.24,1}, selected={.09,.24,.25,1},
    white={.91,.95,.98,1}, muted={.61,.71,.79,1}, dim={.44,.55,.64,1},
    accent={.40,.91,.82,1}, dark={.035,.13,.15,1}, warning={1,.66,.36,1},
}
local function color(c) g.setColor(table.unpack(c)) end
local function shape(r,c,radius,line)
    color(c); g.rectangle(line and "line" or "fill",r.x,r.y,r.w,r.h,radius or 0,radius or 0)
end
local function rect_contains(r,x,y)
    return r and x>=r.x and y>=r.y and x<r.x+r.w and y<r.y+r.h
end
local function shorten(t,f,w)
    t=tostring(t or ""):gsub("[\r\n\t]"," ")
    if f:getWidth(t)<=w then return t end
    local suffix="…"
    if f:getWidth(suffix)>w then return "" end
    local n=utf8.len(t)
    if not n then return suffix end
    -- Binary search avoids breaking a Cyrillic/UTF-8 character.
    local lo,hi=0,n
    while lo<hi do
        local mid=math.floor((lo+hi+1)/2)
        local pos=utf8.offset(t,mid+1) or (#t+1)
        if f:getWidth(t:sub(1,pos-1)..suffix)<=w then lo=mid else hi=mid-1 end
    end
    return t:sub(1,(utf8.offset(t,lo+1) or #t+1)-1)..suffix
end
local function text(t,r,size,c,align)
    local f=font(size)
    g.setFont(f);color(c)
    t=shorten(t,f,r.w)
    local xx=r.x
    if align=="center" then xx=xx+(r.w-f:getWidth(t))/2
    elseif align=="right" then xx=xx+r.w-f:getWidth(t) end
    g.print(t,math.floor(xx+.5),math.floor(r.y+(r.h-f:getHeight())/2+.5))
end
local function paragraph(t,r,size,c)
    local f=font(size);g.setFont(f); color(c)
    -- Native scissor keeps even malformed or unusually long scene metadata inside the card.
    g.setScissor(r.x,r.y,r.w,r.h)
    g.printf(tostring(t or ""),r.x,r.y,r.w,"left")
    g.setScissor()
end
local function duration(e)
    local n=math.max(0,math.floor(e.duration or 0))
    return ("%02d:%02d"):format(math.floor(n/60),n%60)
end
local function ready_count()
    local n=0
    for _,e in ipairs(entries) do if e.ready then n=n+1 end end
    return n
end
local function draw_loading()
    local a=loading_avi
    if not a then return end
    local sw,sh=g.getDimensions()
    g.setColor(.055,.075,.105,1);g.rectangle("fill",0,0,sw,sh)
    local scale=math.min(sw/900,sh/520,1.8)
    local w=math.floor(420*scale);local x=(sw-w)/2
    local y=sh/2-62*scale
    local function tf(t,yy,h,size,c)
        text(t,{x=x,y=yy,w=w,h=h*scale},size*scale,c,"center")
    end
    tf("VITAL FILMMAKER",y,24,14,C.accent)
    tf("Подготовка видео…",y+32*scale,34,25,C.white)
    tf(a.entry.title,y+70*scale,22,15,C.muted)
    local bar={x=x,y=y+110*scale,w=w,h=5*scale}
    shape(bar,C.border,3*scale)
    local v=math.floor((love.timer.getTime()*100*scale)%(w*.78))
    shape({x=x+v,y=bar.y,w=w*.22,h=bar.h},C.accent,3*scale)
    tf("Игровой мир на паузе  ·  Esc — отмена",y+128*scale,22,13,C.muted)
    a.drawn=true
end

function love.draw()
    if loading_avi then draw_loading();return end
    if active_avi then local ok,err=pcall(draw_avi);if not ok then stop_avi("draw failed");fail(tostring(err)) end;return end
    if not menu then return end
    local sw,sh=g.getDimensions()
    if sw<=0 or sh<=0 then return end
    local s=math.min((sw-12)/900,(sh-12)/520,2.0)
    if s<=0 then return end
    local ox,oy=math.floor((sw-900*s)/2),math.floor((sh-520*s)/2)
    local function R(x,y,w,h)
        local x1,y1=math.floor(ox+x*s+.5),math.floor(oy+y*s+.5)
        return {x=x1,y=y1,w=math.max(1,math.floor(ox+(x+w)*s+.5)-x1),h=math.max(1,math.floor(oy+(y+h)*s+.5)-y1)}
    end
    local function box(x,y,w,h,c,rad,outline) shape(R(x,y,w,h),c,(rad or 6)*s,outline) end
    local function T(t,x,y,w,h,size,c,align) text(t,R(x,y,w,h),size*s,c,align) end
    local mx,my=-1,-1
    if love.mouse and love.mouse.getPosition then mx,my=love.mouse.getPosition() end
    local function button(r,label,kind,enabled)
        local hot=enabled and rect_contains(r,mx,my)
        local fill,fg,border
        if not enabled then fill,fg,border=C.panel,C.dim,C.border
        elseif kind=="primary" then fill,fg,border=hot and { .54,1,.90,1 } or C.accent,C.dark,C.accent
        else fill,fg,border=hot and C.hover or C.row,C.white,C.border end
        shape(r,fill,7*s);shape(r,border,7*s,true)
        text(label,r,17*s,fg,"center")
    end

    color({0,0,0,.62});g.rectangle("fill",0,0,sw,sh)
    box(0,0,900,520,C.bg,12)
    box(0,0,900,520,C.border,12,true)
    box(16,16,4,50,C.accent,2)
    -- Compact film-inspired mark, drawn with native primitives (no external assets).
    box(31,20,43,43,C.selected,8)
    box(42,31,21,21,C.accent,3,true)
    box(46,27,4,5,C.accent,1);box(55,27,4,5,C.accent,1)
    color(C.accent)
    local tri=R(49,37,8,10)
    g.polygon("fill",tri.x,tri.y,tri.x+tri.w,tri.y+tri.h/2,tri.x,tri.y+tri.h)
    T("VITAL FILMMAKER",87,16,520,20,14,C.accent)
    T("Просмотр кат-сцен",87,35,520,33,28,C.white)
    local ready=ready_count()
    box(665,23,176,35,C.panel,7)
    T(("%d из %d готовы"):format(ready,#entries),671,23,164,35,15,C.muted,"center")
    rect.closeTop=R(852,23,30,35)
    button(rect.closeTop,"×","secondary",true)
    box(18,76,864,1,C.border,0)

    -- Scene library and selected-scene inspector.
    box(18,88,500,342,C.panel,8)
    box(18,88,500,342,C.border,8,true)
    box(532,88,350,342,C.panel,8)
    box(532,88,350,342,C.border,8,true)
    rect.rf2=R(30,96,156,24);rect.avi=R(192,96,156,24)
    button(rect.rf2,("RF2  ·  %d"):format(#library.rf2),tab=="rf2" and "primary" or "secondary",true)
    button(rect.avi,("AVI  ·  %d"):format(#library.avi),tab=="avi" and "primary" or "secondary",true)
    T(("%02d / %02d"):format(#entries>0 and selected or 0,#entries),420,96,78,25,12,C.dim,"right")
    local top,row_h,count=126,48,6
    first=math.max(1,math.min(first,math.max(1,#entries-count+1)))
    if selected<first then first=selected elseif selected>=first+count then first=selected-count+1 end
    rows={}
    for i=first,math.min(#entries,first+count-1) do
        local e=entries[i]; local ry=top+(i-first)*row_h
        local rr=R(30,ry,474,44);rr.index=i;rows[#rows+1]=rr
        local chosen=i==selected;local hot=rect_contains(rr,mx,my)
        shape(rr,chosen and C.selected or (hot and C.hover or C.row),6*s)
        if chosen then
            shape(rr,C.accent,6*s,true)
            box(30,ry+6,3,32,C.accent,2)
        end
        box(41,ry+8,28,28,chosen and C.dark or C.bg,5)
        T(("%02d"):format(i),41,ry+8,28,28,12,chosen and C.accent or C.muted,"center")
        T(e.title,80,ry+2,300,23,18,e.ready and C.white or C.warning)
        T(e.folder,80,ry+23,300,18,13,C.muted)
        T(e.ready and duration(e) or "Ошибка",385,ry+4,105,19,14,e.ready and C.white or C.warning,"right")
        T(e.ready and "ГОТОВА" or "НЕДОСТУПНА",385,ry+23,105,17,12,e.ready and C.accent or C.warning,"right")
    end
    if #entries>count then
        local track=R(510,126,3,count*row_h-4)
        shape(track,C.border,2*s)
        local length=math.max(16*s,track.h*count/#entries)
        local offset=(track.h-length)*(first-1)/(#entries-count)
        shape({x=track.x,y=track.y+offset,w=track.w,h=length},C.accent,2*s)
    end
    if #entries==0 then
        T(tab=="avi" and "Нет AVI-роликов" or "Нет пользовательских кат-сцен",43,180,450,32,20,C.white,"center")
        paragraph(tab=="avi" and "Поместите AVI (WMV3) в папку AVI/BP-LUA игры и нажмите «Обновить»." or "Экспортируйте сцену в VITAL FilmMaker, установите её в папку RF2/CUTSCENES игры и нажмите «Обновить».",R(55,222,426,110),15*s,C.muted)
    end

    local e=entries[selected]
    T(tab=="avi" and "ВЫБРАННЫЙ РОЛИК" or "ВЫБРАННАЯ СЦЕНА",548,98,318,24,14,C.muted)
    if e then
        local tf=font(20*s)
        local _,lines=tf:getWrap(e.title,R(548,124,318,42).w)
        if #lines<2 then
            T(e.title,548,124,318,39,23,C.white)
        else
            T(lines[1],548,124,318,21,20,C.white)
            T(table.concat(lines," ",2),548,145,318,21,20,C.white)
        end
        T(e.folder,548,166,318,19,13,C.muted)
        local badge=e.ready and C.accent or C.warning
        box(548,188,318,29,e.ready and C.selected or {.20,.13,.09,1},5)
        T(e.ready and "ГОТОВА К ПРОСМОТРУ" or "ТРЕБУЕТСЯ ИСПРАВЛЕНИЕ",558,188,298,29,14,badge)
        if e.ready then
            local function metric(label,value,x,y)
                box(x,y,153,63,C.bg,7)
                T(label,x+10,y+5,133,19,14,C.muted)
                T(value,x+10,y+25,133,32,23,C.white)
            end
            metric("Длительность",duration(e),548,228)
            metric("Частота кадров",("%g FPS"):format(e.fps),713,228)
            if e.kind=="avi" then
                metric("Разрешение",("%d×%d"):format(e.width,e.height),548,301)
                metric("Кодек","WMV3",713,301)
            else
                metric("Актёры / объекты",tostring(e.actors),548,301)
                metric("Локация / SMID",tostring(e.smid),713,301)
            end
            box(548,375,318,39,C.bg,6)
            T("Звуковая дорожка",560,375,176,39,13,C.muted)
            T(e.audio and (e.kind=="avi" and "PCM" or "WAV") or "Нет звука",737,375,116,39,14,e.audio and C.accent or C.dim,"right")
        else
            paragraph(e.error or "Сцена недоступна для запуска.",R(548,230,318,123),16*s,C.warning)
            paragraph("Исправьте экспорт и обновите библиотеку. Недоступные сцены запускаться не будут.",R(548,354,318,64),13*s,C.muted)
        end
    else
        T("Сцена не выбрана",548,142,318,38,22,C.white)
        paragraph("Здесь появятся длительность, FPS, локация, число объектов и состояние файлов выбранной сцены.",R(548,194,318,132),15*s,C.muted)
    end

    box(18,440,864,1,C.border,0)
    T(status,22,444,860,21,14,status_error and C.warning or C.muted)
    rect.refresh=R(20,471,138,35)
    rect.close=R(574,471,110,35)
    rect.play=R(696,471,184,35)
    button(rect.refresh,"Обновить","secondary",true)
    T("Tab  Раздел",172,471,124,35,14,C.muted)
    T("Enter  Играть",300,471,130,35,14,C.muted)
    T("Esc  Закрыть",434,471,128,35,14,C.muted)
    button(rect.close,"Закрыть","secondary",true)
    button(rect.play,"Воспроизвести","primary",e and e.ready)
end

-- Public companion API, shared through require("bp"). Requests are queued for
-- the next game frame; there is no native call from user trigger callbacks.
local Cinematics={}
local function public_scan(kind)
    local result={}
    local root=get_game_dir()
    if not root or root=="" then return result end
    if kind=="rf2" then
        for _,name in ipairs(fs.getDirectoryItems(root.."/RF2/CUTSCENES")) do
            local e=load_scene(root,name);if e then result[#result+1]=e end
        end
    elseif kind=="avi" then
        for _,name in ipairs(fs.getDirectoryItems(root..avi_folder)) do
            if name:lower():match("%.avi$") then result[#result+1]=avi_info(root,name) end
        end
    end
    table.sort(result,function(a,b)return a.folder:upper()<b.folder:upper() end)
    return result
end
function Cinematics.list(kind)
    if kind~="rf2" and kind~="avi" then return nil,"Укажите rf2 или avi" end
    local out={}
    for _,e in ipairs(public_scan(kind)) do
        out[#out+1]={id=e.id,name=e.folder,title=e.title,kind=e.kind,ready=e.ready,
            error=e.error,duration=e.duration,fps=e.fps,smid=e.smid,width=e.width,height=e.height,audio=e.audio}
    end
    return out
end
function Cinematics.state()
    if loading_avi then return "loading","avi",loading_avi.entry.folder end
    if active_avi then return "playing","avi",active_avi.entry.folder end
    if playing then return "playing","rf2",playing.id end
    if pending then return "queued",pending.kind,pending.id end
    if menu then return "menu" end
    return "idle"
end
function Cinematics.is_busy() return Cinematics.state()~="idle" end
local function request(kind,name)
    if type(name)~="string" or name=="" or #name>96 then return false,"Неверное имя сцены" end
    if not is_game() then return false,"Требуется активная одиночная игра" end
    if Cinematics.is_busy() or ui.captured() then return false,"Просмотрщик или интерфейс занят" end
    local ns=native_state()
    if not ns or ns.active or (ns.story~=0 and ns.story~=4) then return false,"Нативная сцена сейчас занята" end
    local wanted=name:upper()
    for _,e in ipairs(public_scan(kind)) do
        if e.id:upper()==wanted or e.folder:upper()==wanted then
            if not e.ready then return false,e.error end
            pending=e;info(("API queued=%s %s"):format(kind,e.folder))
            return true
        end
    end
    return false,"Сцена не найдена: "..name
end
function Cinematics.play_rf2(id) return request("rf2",id) end
function Cinematics.play_avi(filename) return request("avi",filename) end
function Cinematics.stop_avi()
    if pending and pending.kind=="avi" then pending=nil;return true end
    if active_avi or loading_avi then stop_avi("API stop");return true end
    return false,"AVI не воспроизводится"
end
function Cinematics.status() return status,status_error end
bp.cinematics=Cinematics

events.on("shutdown",function() if bp.cinematics==Cinematics then bp.cinematics=nil end;if active_avi or loading_avi or owned_pause then stop_avi("shutdown") end;close() end)
info("ready 0.1.3; NumPad - / RF2 & AVI")
