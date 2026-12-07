#define _GNU_SOURCE
#include <unistd.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
static ssize_t(*r_read)(int,void*,size_t);
static int(*r_openat)(int,const char*,int,...);
static long EOFF=-1; static char BASE[256];
static int tfd=-1; static long toff=0;
static void init(void){ if(EOFF<0){ const char*o=getenv("EIO_OFF"); EOFF=o?atol(o):4096;
  const char*b=getenv("EIO_BASENAME"); snprintf(BASE,sizeof BASE,"%s",b?b:""); } }
static int(*r_open)(const char*,int,...);
static int(*r_open64)(const char*,int,...);
static void mark(int fd,const char*path){ const char*bn=strrchr(path,'/'); bn=bn?bn+1:path;
  if(fd>=0 && *BASE && !strcmp(bn,BASE)){ tfd=fd; toff=0; } }
int open(const char*path,int flags,...){
  if(!r_open)r_open=dlsym(RTLD_NEXT,"open"); init();
  mode_t m=0; if(flags&O_CREAT){va_list a; va_start(a,flags); m=va_arg(a,int); va_end(a);}
  int fd=r_open(path,flags,m); mark(fd,path); return fd;
}
int open64(const char*path,int flags,...){
  if(!r_open64)r_open64=dlsym(RTLD_NEXT,"open64"); init();
  mode_t m=0; if(flags&O_CREAT){va_list a; va_start(a,flags); m=va_arg(a,int); va_end(a);}
  int fd=r_open64(path,flags,m); mark(fd,path); return fd;
}
int openat(int d,const char*path,int flags,...){
  if(!r_openat)r_openat=dlsym(RTLD_NEXT,"openat"); init();
  mode_t m=0; if(flags&O_CREAT){va_list a; va_start(a,flags); m=va_arg(a,int); va_end(a);}
  int fd=r_openat(d,path,flags,m);
  const char*bn=strrchr(path,'/'); bn=bn?bn+1:path;
  if(fd>=0 && *BASE && !strcmp(bn,BASE)){ tfd=fd; toff=0; }
  return fd;
}
ssize_t read(int fd,void*buf,size_t n){
  if(!r_read)r_read=dlsym(RTLD_NEXT,"read"); init();
  if(fd==tfd){
    if(toff>=EOFF){ errno=EIO; return -1; }
    size_t cap=EOFF-toff; if(n>cap)n=cap;
    ssize_t k=r_read(fd,buf,n); if(k>0)toff+=k; return k;
  }
  return r_read(fd,buf,n);
}
