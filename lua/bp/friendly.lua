-- Public, readable names. Existing Lua helpers and native engine names stay compatible.
local F = {}
local aliases = {
    player = { get_pointer="ptr", get_id="id", is_alive="alive", get_money="money", get_health="hp_total",
        get_body_health="body_hp", heal_fully="full_heal", get_armor="armor", get_experience="experience",
        get_weapon_sid="weapon_sid", get_stats="stats", get_aim_target="aim_target", get_skill="skill" },
    entity = { find_by_id="get", get_id="id", is_valid="valid", get_type="type", get_type_id="type_id",
        get_position="pos", get_rotation="angles", get_state="state", get_sid="sid", get_name="name",
        get_location="location", get_distance="distance", is_dead="dead", find_nearest="nearest", iterate="each" },
    vehicle = { get_current="current", get_kind="kind", get_health="health", get_fuel="fuel", get_name="name", is_armed="armed" },
    car = { get_driver="driver", get_velocity="velocity", get_owner_side="owner_side", get_key_sid="key_sid", is_occupied="occupied", is_locked="locked", find_nearest="nearest" },
    inventory = { get_items="list", get_count="count", get_weight="weight", get_max_weight="max_weight", get_money="money",
        get_item_mass="mass", get_item_info="describe", add_item="add", remove_item="remove", use_item="use" },
    time = { get_date_and_time="get", set_time="set", get_days_in_month="month_days" },
    map = { get_route="route", get_target="target", get_markers="markers", add_marker="set_marker" },
    dialog = { is_active="active", is_line_visible="line_shown", are_choices_visible="choices_shown", select_choice="select" },
    missions = { get_list="list", get_active="active", get_active_point="active_point", add_custom="mod_add", update_custom="mod_step", remove_custom="mod_remove" },
    journal = { get_entries="entries", get_speakers="speakers" },
    side = { get_name="name", get_rank="rank", set_rank="set", change_rank="add", get_entity_side="of", get_all="all" },
    npc = { spawn_actor="spawn", remove_actor="remove", get_state="state", get_alert="alert", move_to="go_to", is_following="following" },
    texture = { get_list="list", find_by_name="find", read_image="read", write_image="write", restore_original="restore" },
    sid = { get_record="record", get_parent="parent", get_name="name", get_model="model" },
    taxi = { get_points="points", travel_to="go", cancel_trip="cancel" },
}
local types = { i="integer", u="unsigned_integer", h="short_integer", c="byte", b="boolean", p="pointer", s="string", f="float", d="double", q="integer64" }
function F.native_alias(name)
    local base, suffix = name:match("^(.-)__(.*)$")
    if not base then return nil end
    local signature, variant = suffix:match("^([a-z]*)_(%d+)$")
    signature = signature or suffix
    local parts = {}
    for char in signature:gmatch(".") do if not types[char] then return nil end; parts[#parts+1] = types[char] end
    local result = base .. (#parts == 0 and "_without_arguments" or "_with_" .. table.concat(parts,"_and_"))
    return variant and result .. "_variant_" .. variant or result
end
function F.native_aliases(funcs)
    local map, names = {}, {}
    for name in pairs(funcs) do names[#names+1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local alias = F.native_alias(name)
        if alias and not funcs[alias] and not map[alias] then map[alias] = name end
    end
    return map
end
function F.install(bp)
    local function apply(key, mod)
        if type(mod) ~= "table" or not aliases[key] then return mod end
        for new, old in pairs(aliases[key]) do if type(mod[old]) == "function" and mod[new] == nil then mod[new] = mod[old] end end
        if key == "player" then
            mod.get_position = function() local actor = mod.ptr(); if actor then return bp.entity.get_position(actor) end end
            mod.get_position_meters = function() local x,y,z = mod.get_position(); if x then local unit=bp.known.world_unit; return x/unit,y/unit,z/unit end end
        elseif key == "vehicle" then
            mod.get_speed = function(vehicle, now)
                if not vehicle then if not bp.in_game() then return nil end; vehicle = mod.current() end
                if not vehicle then return nil end
                return mod.speed(vehicle, now or time.now())
            end
            mod.get_speed_kmh = function(vehicle, now) local speed=mod.get_speed(vehicle, now); return speed and speed*3.6 end
        end
        return mod
    end
    local mt = getmetatable(bp)
    local old = mt.__index
    mt.__index = function(t,key) return apply(key,old(t,key)) end
    for key in pairs(aliases) do if rawget(bp,key) then apply(key,rawget(bp,key)) end end
end
return F
