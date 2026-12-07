#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
cat > /tmp/cpp_getline_victim.cpp <<'EOF'
#include <iostream>
#include <streambuf>
#include <string>
#include <cstring>
struct poisoned : std::streambuf {
    const char *p = "alice\nbob\n"; bool served=false, throw_mode;
    explicit poisoned(bool t):throw_mode(t){}
    int underflow() override {
        if (served) {                                   // integrity failure
            if (throw_mode) throw std::ios_base::failure("EIO"); // libstdc++
            return traits_type::eof();                           // libc++
        }
        served=true; setg((char*)p,(char*)p,(char*)p+strlen(p));
        return traits_type::to_int_type(*p);
    }
};
static void run(const char*name, bool throw_mode){
    poisoned sb(throw_mode); std::istream in(&sb);
    in.exceptions(std::ios::goodbit);                   // typical: no exceptions armed
    std::string line; int n=0;
    while (std::getline(in, line)) n++;                 // the canonical idiom
    std::cout << name << ": lines=" << n
              << "  eof=" << in.eof() << "  bad=" << in.bad()
              << (in.bad() ? "  (error IS visible via bad())"
                           : "  (looks EXACTLY like clean EOF)") << "\n";
}
int main(){
    run("libstdc++ (throw->badbit)", true);
    run("libc++    (eof  ->eofbit)", false);
    std::cout << "\n=> both loops stop at the tampered line; under libc++ the read\n"
                 "   error is indistinguishable from end-of-file.\n";
}
EOF
g++ -O2 /tmp/cpp_getline_victim.cpp -o /tmp/cpp_getline_victim
/tmp/cpp_getline_victim
