#include "AxsCacheKeeperImageFrameworkSource.h"
#include <stdio.h>

int main(void) {
    const char *supported[]={"5.15.5","5.21.7","5.18.7","5.18.8","5.18.11","5.19.1","5.21.1","5.21.3"};
    const char *unknown[]={NULL,"","5.1.2","5.10.4","5.18","5.18.70","5.18.7.1","5.19.0","5.21.2","5.22.0"," 5.18.7","5.18.7 "};
    for (size_t i=0;i<sizeof(supported)/sizeof(supported[0]);i++) if (!AxsCacheKeeperImageFrameworkVersionSupported(supported[i],strlen(supported[i]))) {
        fprintf(stderr,"FAIL: image-framework-source: reviewed version %s rejected\n",supported[i]);return 1;
    }
    for (size_t i=0;i<sizeof(unknown)/sizeof(unknown[0]);i++) if (AxsCacheKeeperImageFrameworkVersionSupported(unknown[i],unknown[i] ? strlen(unknown[i]) : 0)) {
        fprintf(stderr,"FAIL: image-framework-source: unreviewed version accepted\n");return 1;
    }
    const char embedded[]="5.18.7\0suffix";
    if (AxsCacheKeeperImageFrameworkVersionSupported(embedded,sizeof(embedded)-1) ||
        AxsCacheKeeperImageFrameworkVersionSupported("5.18.7",5)) {
        fputs("FAIL: image-framework-source: length or embedded NUL bypass\n",stderr);return 1;
    }
    puts("PASS: image-framework-source: eight reviewed versions and fourteen rejection boundaries");return 0;
}
