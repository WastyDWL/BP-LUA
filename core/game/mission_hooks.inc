// Included inside the game hooks namespace, with fire_mission already defined.
typedef void (__cdecl *Mis1_t)(int);
typedef void (__cdecl *Mis2_t)(int, int);
typedef void (__cdecl *Mis3_t)(int, unsigned long, int);
Mis1_t g_orig_mtake = nullptr, g_orig_mremove = nullptr;
Mis3_t g_orig_maccomplish = nullptr;
Mis2_t g_orig_mfailed = nullptr;
void __cdecl hook_mtake(int a) { g_orig_mtake(a); fire_mission("take", a, 0); }
void __cdecl hook_mremove(int a) { g_orig_mremove(a); fire_mission("remove", a, 0); }
void __cdecl hook_maccomplish(int a, unsigned long b, int c) { g_orig_maccomplish(a, b, c); fire_mission("accomplish", a, (int)b); }
void __cdecl hook_mfailed(int a, int b) { g_orig_mfailed(a, b); fire_mission("failed", a, b); }
int l_mission_call(lua_State* L) {
    std::string fn = luaL_checkstring(L, 1);
    int a = (int)luaL_checkinteger(L, 2), b = (int)luaL_optinteger(L, 3, 0);
    if (fn == "take" && g_orig_mtake) g_orig_mtake(a);
    else if (fn == "remove" && g_orig_mremove) g_orig_mremove(a);
    else if (fn == "accomplish" && g_orig_maccomplish) g_orig_maccomplish(a, (unsigned long)b, (int)luaL_optinteger(L, 4, 1));
    else if (fn == "failed" && g_orig_mfailed) g_orig_mfailed(a, b);
    else return luaL_error(L, "mission.call: %s не перехвачена", fn.c_str());
    return 0;
}
