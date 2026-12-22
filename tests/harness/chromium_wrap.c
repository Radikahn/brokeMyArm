// Takes the place of bin/wine in a copy of an engine, so that chromium_spy.m is loaded into
// every Wine process. The sandbox starts Wine with an empty environment, which drops DYLD_*.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <mach-o/dyld.h>
int main(int n, char **v) { char p[2000], q[2100]; uint32_t s = sizeof p; _NSGetExecutablePath(p, &s);
  char *e = strrchr(p, '/'); *e = 0; snprintf(q, sizeof q, "%s/chromium_spy.dylib", p); if (getenv("WINESPY_DIR")) setenv("DYLD_INSERT_LIBRARIES", q, 1);
  snprintf(q, sizeof q, "%s/wine.real", p); v[0] = q; execv(q, v); perror(q); return 1; }
