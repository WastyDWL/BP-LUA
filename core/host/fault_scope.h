#pragma once
// Native calls wrapped in SEH are allowed to fail; the Lua bridge reports
// those failures explicitly. Do not spend the crash report quota on them.
namespace bp::fault_scope {
inline thread_local unsigned native_depth=0;
struct NativeCall {
    NativeCall(){++native_depth;}
    ~NativeCall(){--native_depth;}
    NativeCall(const NativeCall&)=delete;
    NativeCall& operator=(const NativeCall&)=delete;
};
}
