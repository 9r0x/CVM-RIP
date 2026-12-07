#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
cat > /tmp/glibc_stdio_victim.c <<'EOF'
#define _GNU_SOURCE
#include <stdio.h>
#include <errno.h>
#include <string.h>
static const char *good = "alice\nbob\n";   /* the readable prefix */
static int served;
static ssize_t rd(void *c, char *buf, size_t n) {
    if (served) { errno = EIO; return -1; }               /* integrity failure */
    size_t k = strlen(good); if (k > n) k = n;
    memcpy(buf, good, k); served = 1; return k;
}
static FILE *poison(void){ served=0; cookie_io_functions_t f={.read=rd}; return fopencookie(NULL,"r",f); }

int main(void){
    { FILE *f=poison(); char *l=0; size_t n=0; int c=0;
      while (getline(&l,&n,f)!=-1) c++;
      printf("getline : returned %d lines then stopped;  feof=%d ferror=%d\n", c, feof(f), ferror(f)); }
    { FILE *f=poison(); char buf[256]; int c=0;
      while (fgets(buf,sizeof buf,f)) c++;
      printf("fgets   : returned %d lines then stopped;  feof=%d ferror=%d\n", c, feof(f), ferror(f)); }
    { FILE *f=poison(); char buf[4096];
      size_t got = fread(buf,1,sizeof buf,f);
      printf("fread   : got %zu bytes (short read == EOF);  feof=%d ferror=%d\n", got, feof(f), ferror(f)); }
    puts("\n=> every loop stopped as if the file ended; only ferror() -- which the");
    puts("   idioms never check -- reveals the EIO. A guest allowlist read this way");
    puts("   silently loses every line after the tampered sector.");
    return 0;
}
EOF
cc -O2 /tmp/glibc_stdio_victim.c -o /tmp/glibc_stdio_victim
/tmp/glibc_stdio_victim
