#ifdef NDEBUG
#undef NDEBUG // regressions must remain active in Release builds
#endif

#include <cassert>
#include <cstdint>
#include <cstdarg>
#include <cstring>
#include <cstdio>
#include <string>
#include <type_traits>
#include "../../core/game/mouse_layout.h"
static_assert(sizeof(void*)==4,"regression must run in 32-bit process");
struct lua_State{ const char* fn; int a,b,c; bool has_b,has_c; };
const char* luaL_checkstring(lua_State* l,int){return l->fn;}
long long luaL_checkinteger(lua_State* l,int){return l->a;}
long long luaL_optinteger(lua_State* l,int i,int d){return i==3?(l->has_b?l->b:d):(l->has_c?l->c:d);}
int luaL_error(lua_State*,const char*,...){return -1;}
static int events=0, calls=0, seen_a,seen_c,trigger=3;
static unsigned long seen_b;
static const char* event_name;
void fire_mission(const char* fn,int a,int b){assert(calls>0);++events;event_name=fn;assert(a==seen_a);assert(b==(int)seen_b);}
#include "../../core/game/mission_hooks.inc"
void __cdecl fake_accomplish(int a,unsigned long b,int c){++calls;seen_a=a;seen_b=b;seen_c=c;if(!b&&c)trigger=2;}
void __cdecl fake_one(int a){++calls;seen_a=a;seen_b=0;}
void __cdecl fake_two(int a,int b){++calls;seen_a=a;seen_b=(unsigned long)b;}
static void test_mission(){
 static_assert(std::is_same_v<decltype(&hook_maccomplish),Mis3_t>);
 g_orig_maccomplish=fake_accomplish;g_orig_mtake=fake_one;g_orig_mremove=fake_one;g_orig_mfailed=fake_two;
 hook_maccomplish(9900,0,0);assert(seen_a==9900&&seen_b==0&&seen_c==0&&trigger==3&&events==1&&!strcmp(event_name,"accomplish"));
 hook_maccomplish(9000,0,0);assert(seen_c==0&&trigger==3&&events==2);
 hook_maccomplish(9000,0,1);assert(seen_c==1&&trigger==2&&events==3);
 trigger=3;hook_maccomplish(9000,7,1);assert(seen_b==7&&trigger==3&&events==4);
 lua_State l{"accomplish",9900,0,0,true,true};assert(l_mission_call(&l)==0&&seen_c==0&&trigger==3&&events==4);
 l.has_c=false;assert(l_mission_call(&l)==0&&seen_c==1&&trigger==2&&events==4);
 l.has_c=true;l.c=7;assert(l_mission_call(&l)==0&&seen_c==7&&events==4);
 hook_mtake(17);assert(events==5&&!strcmp(event_name,"take"));
 hook_mremove(18);assert(events==6&&!strcmp(event_name,"remove"));
 hook_mfailed(19,2);assert(events==7&&!strcmp(event_name,"failed"));
 puts("PASS native x86 3-argument forwarding; explicit 0 preserves GT=3, default 1, event compatibility");
}

static uint8_t steam[]={0xa1,0xe4,0xda,0x40,0x59,0x8b,0x10,0x6a,0x05,0x56,0x50,0xff,0x52,0x34,0x85,0xc0,0x0f,0x85,0xfc,0x01,0x00,0x00,0xa1,0xe4,0xda,0x40,0x59,0x8b,0x08,0x68,0x94,0x92,0x08,0x55,0x50,0xff,0x51,0x2c};

static uint8_t sdk[]={0xa1,0xe4,0xea,0x40,0x59,0x8b,0x10,0x6a,0x05,0x56,0x50,0xff,0x52,0x34,0x85,0xc0,0x0f,0x85,0xfc,0x01,0x00,0x00,0xa1,0xe4,0xea,0x40,0x59,0x8b,0x08,0x68,0xa4,0xa2,0x08,0x55,0x50,0xff,0x51,0x2c};

static void test_layout(){
 using namespace bp::gfx::mouse_layout;
 assert(matches(steam,sizeof steam,0x55000000,0x442f000,known[0]));
 assert(matches(sdk,sizeof sdk,0x55000000,0x4430000,known[1]));
 assert(!matches(steam,sizeof steam,0x55000000,0x442f000,known[1]));
 assert(!matches(sdk,sizeof sdk,0x55000000,0x4430000,known[0]));
 assert(!matches(sdk,37,0x55000000,0x4430000,known[1]));
 assert(!matches(sdk,sizeof sdk,0x55000000,0x440eae5,known[1]));
 uint8_t copy[38];memcpy(copy,sdk,sizeof copy);copy[10]^=1;assert(!matches(copy,sizeof copy,0x55000000,0x4430000,known[1]));
 memcpy(copy,sdk,sizeof copy);copy[23]^=1;assert(!matches(copy,sizeof copy,0x55000000,0x4430000,known[1]));
 memcpy(copy,sdk,sizeof copy);uint32_t slot=0x56000000+known[1].slot_rva;memcpy(copy+1,&slot,4);memcpy(copy+23,&slot,4);
 assert(matches(copy,sizeof copy,0x56000000,0x4430000,known[1]));
 puts("PASS real SDK/Steam signatures, relocation, wrong/unknown/truncated layout rejection");
}
int main(){test_mission();test_layout();return 0;}
