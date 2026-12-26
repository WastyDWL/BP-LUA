#include "focus_policy.h"
#include <cstdio>
#define CHECK(x) if(!(x)){std::fprintf(stderr,"FAIL %s\n",#x);return 1;}
int main(){using namespace bp::focus_policy;auto a=fit(0,0,1600,900,1600,900);CHECK(a.w==1600&&a.h==900);auto b=fit(-1600,0,1600,900,1024,768);CHECK(b.x==-1400&&b.w==1200&&b.h==900);DeviceState s;CHECK(s.should_draw(true,false));CHECK(s.set(false));CHECK(!s.should_draw(true,false));CHECK(!s.set(false));CHECK(s.set(true));CHECK(s.should_draw(true,false)&&!s.should_draw(false,false)&&!s.should_draw(true,true));std::puts("PASS focus state and borderless aspect policy");}
