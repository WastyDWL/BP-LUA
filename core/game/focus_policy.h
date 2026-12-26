#pragma once
#include <cstdint>
namespace bp::focus_policy {
struct Rect {int x,y,w,h;};
inline Rect fit(int left,int top,int width,int height,int bw,int bh){
 if(width<=0||height<=0||bw<=0||bh<=0)return {left,top,width,height};
 // A rounded windowed backbuffer can differ by one pixel from the monitor aspect.
 const int64_t delta=int64_t(width)*bh-int64_t(height)*bw;
 if(delta>=-int64_t(bh)&&delta<=int64_t(bh))return {left,top,width,height};
 int w=width,h=height;
 if(int64_t(width)*bh>int64_t(height)*bw)w=int(int64_t(height)*bw/bh);
 else h=int(int64_t(width)*bh/bw);
 return {left+(width-w)/2,top+(height-h)/2,w,h};
}
struct DeviceState {
 bool available = true;
 bool set(bool next){bool changed=available!=next;available=next;return changed;}
 bool should_draw(bool cooperative,bool iconic)const{return available&&cooperative&&!iconic;}
};
}
