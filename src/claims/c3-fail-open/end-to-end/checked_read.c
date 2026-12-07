#define _GNU_SOURCE
#include <stdio.h>
int main(int argc,char**argv){
  const char*p=argc>1?argv[1]:"/dev/stdin";
  FILE*f=fopen(p,"r"); if(!f){printf("OPEN-FAIL (fail-closed)\n");return 2;}
  char*l=0; size_t n=0; int lines=0; while(getline(&l,&n,f)!=-1) lines++;
  if(ferror(f)){printf("IO-ERROR after %d lines (fail-closed: reject)\n",lines);return 2;}
  printf("clean read: %d lines\n",lines); return 0;
}
