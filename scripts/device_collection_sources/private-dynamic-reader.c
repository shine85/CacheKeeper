/* Current-image technical evidence only. No Objective-C runtime, cache or process IO. */
#define _POSIX_C_SOURCE 200809L
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE 1
#endif
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <errno.h>
#include <sys/stat.h>
#include <fcntl.h>
#ifdef _WIN32
#include <io.h>
#include <windows.h>
#define CK_OPEN _open
#define CK_CLOSE _close
#define CK_FSTAT _fstat64
#define CK_STAT struct _stat64
#else
#include <unistd.h>
#define CK_OPEN open
#define CK_CLOSE close
#define CK_FSTAT fstat
#define CK_STAT struct stat
#ifndef O_BINARY
#define O_BINARY 0
#endif
#endif

#define CK_BYTES 8388608u
#define CK_READS 100000u
#define CK_SECONDS 180u
#define CK_SECTIONS 512u
#define CK_SEGMENTS 64u
#define CK_METHOD_BYTES 8192u
#define CK_DATA_MASK UINT64_C(0x0000007ffffffff8)
#ifdef _WIN32
#define CK_REPLACE_WAIT_MS 500u
#define CK_REPLACE_RETRY_MS 10u
#endif

typedef struct { char name[17]; uint64_t vm, size, offset, file_size; } CKSegment;
typedef struct { char name[17], segment[17]; uint64_t vm, size, offset; uint32_t flags; int zero_fill; } CKSection;
typedef struct { const char *owner, *selector; int meta; } CKSpec;
typedef struct { const char *id, *digest; uint32_t file_type; const CKSpec *specs; size_t count; } CKTarget;
#include "private-dynamic-targets.h"
typedef struct { const char *owner, *selector; int meta; uint64_t entry, imp, offset, length; char abi[129]; } CKMethod;
typedef struct {
    int fd; FILE *out; CK_STAT initial; uint64_t size, bytes, begin_ms;
    uint64_t classes_scanned, methods_scanned;
    uint32_t reads, segment_count, section_count; const char *failure;
    const char *progress_path, *phase;
    int progress_error_reported;
    const CKTarget *target;
    CKSegment segments[CK_SEGMENTS]; CKSection sections[CK_SECTIONS];
    uint64_t crypt_offset, crypt_size, functions_offset, functions_size;
    uint8_t *header; size_t header_size;
} CKReader;

static uint32_t ck_u32(const uint8_t *p) { return (uint32_t)p[0]|(uint32_t)p[1]<<8|(uint32_t)p[2]<<16|(uint32_t)p[3]<<24; }
static uint64_t ck_u64(const uint8_t *p) { return ck_u32(p)|(uint64_t)ck_u32(p+4)<<32; }
static void ck_put32(uint8_t *p,uint32_t n) { for(unsigned i=0;i<4;i++)p[i]=(uint8_t)(n>>(8*i)); }
static void ck_put64(uint8_t *p,uint64_t n) { for(unsigned i=0;i<8;i++)p[i]=(uint8_t)(n>>(8*i)); }
static int ck_fail(CKReader *r,const char *reason) { if(!r->failure)r->failure=reason; return 0; }
static int ck_within(uint64_t start,uint64_t count,uint64_t base,uint64_t size) { return start>=base && start-base<=size && count<=size-(start-base); }
static int ck_name(const uint8_t *p) {
    int ended=0;if(!p[0])return 0;
    for(unsigned i=0;i<16;i++) {if(!p[i])ended=1;else if(ended||p[i]<32||p[i]>126)return 0;}return 1;
}
static uint64_t ck_millis(void) {
#ifdef _WIN32
    return GetTickCount64();
#else
    struct timespec t; if(clock_gettime(CLOCK_MONOTONIC,&t))return UINT64_MAX;
    return (uint64_t)t.tv_sec*1000+(uint64_t)t.tv_nsec/1000000;
#endif
}
static uint64_t ck_elapsed_ms(const CKReader *r) {
    uint64_t now=ck_millis();
    return now==UINT64_MAX||r->begin_ms==UINT64_MAX||now<r->begin_ms?UINT64_MAX:now-r->begin_ms;
}
static unsigned long ck_process_id(void) {
#ifdef _WIN32
    return (unsigned long)GetCurrentProcessId();
#else
    return (unsigned long)getpid();
#endif
}
static int ck_atomic_replace(const char *source,const char *destination) {
#ifdef _WIN32
    ULONGLONG started=GetTickCount64();DWORD first_error=0;
    for(;;) {
        if(MoveFileExA(source,destination,MOVEFILE_REPLACE_EXISTING|MOVEFILE_WRITE_THROUGH))return 0;
        DWORD error=GetLastError();if(!first_error)first_error=error;
        /* A reader without FILE_SHARE_DELETE can briefly block replacement.
         * The old snapshot stays intact; persistent denial remains a failure. */
        if((error!=ERROR_ACCESS_DENIED&&error!=ERROR_SHARING_VIOLATION)||
           GetTickCount64()-started>=CK_REPLACE_WAIT_MS) {
            SetLastError(first_error);return -1;
        }
        Sleep(CK_REPLACE_RETRY_MS);
    }
#else
    return rename(source,destination);
#endif
}
static int ck_progress_error(CKReader *r,const char *operation,int error,unsigned long system_code) {
    if(!r->progress_error_reported) {
        r->progress_error_reported=1;
        fprintf(stderr,"progress-io-error operation=%s errno=%d systemCode=%lu phase=%s\n",
                operation,error,system_code,r->phase?r->phase:"starting");
    }
    return 0;
}
static int ck_progress(CKReader *r,const char *state,const char *reason,int complete) {
    uint64_t elapsed=ck_elapsed_ms(r);
    if(elapsed==UINT64_MAX)return ck_progress_error(r,"clock",errno,0);
    size_t path_size=strlen(r->progress_path);
    if(path_size>SIZE_MAX-48)return ck_progress_error(r,"path-length",EOVERFLOW,0);
    char *temporary=malloc(path_size+48);if(!temporary)return ck_progress_error(r,"allocate",errno,0);
    int length=snprintf(temporary,path_size+48,"%s.tmp.%lu",r->progress_path,ck_process_id());
    if(length<0||(size_t)length>=path_size+48){int error=errno;free(temporary);return ck_progress_error(r,"path-format",error,0);}
#ifdef _WIN32
    int fd=CK_OPEN(temporary,_O_WRONLY|_O_CREAT|_O_EXCL|_O_BINARY,_S_IREAD|_S_IWRITE);
#else
    int fd=CK_OPEN(temporary,O_WRONLY|O_CREAT|O_EXCL|O_BINARY,0600);
#endif
    if(fd<0){int error=errno;free(temporary);return ck_progress_error(r,"open",error,0);}
#ifdef _WIN32
    FILE *file=_fdopen(fd,"wb");
#else
    FILE *file=fdopen(fd,"wb");
#endif
    if(!file){int error=errno;CK_CLOSE(fd);remove(temporary);free(temporary);return ck_progress_error(r,"fdopen",error,0);}
    const char *failed_operation=NULL;int failed_errno=0;unsigned long failed_system_code=0;
    int written=fprintf(file,"{\"schemaVersion\":1,\"state\":\"%s\",\"phase\":\"%s\",\"reason\":\"%s\",\"classesScanned\":%llu,\"methodsScanned\":%llu,\"bytesScanned\":%llu,\"elapsedMs\":%llu,\"complete\":%s}\n",
        state,r->phase?r->phase:"starting",reason,
        (unsigned long long)r->classes_scanned,(unsigned long long)r->methods_scanned,
        (unsigned long long)r->bytes,(unsigned long long)elapsed,complete?"true":"false");
    if(written<=0){failed_operation="write";failed_errno=errno;}
    if(!failed_operation&&fflush(file)){failed_operation="flush";failed_errno=errno;}
    if(!failed_operation) {
#ifdef _WIN32
        int synced=_commit(_fileno(file));
#else
        int synced=fsync(fileno(file));
#endif
        if(synced){failed_operation="sync";failed_errno=errno;}
    }
    if(fclose(file)&&!failed_operation){failed_operation="close";failed_errno=errno;}
    if(!failed_operation&&ck_atomic_replace(temporary,r->progress_path)) {
        failed_operation="replace";
#ifdef _WIN32
        failed_system_code=(unsigned long)GetLastError();
#else
        failed_errno=errno;
#endif
    }
    if(failed_operation)remove(temporary);
    free(temporary);
    return failed_operation?ck_progress_error(r,failed_operation,failed_errno,failed_system_code):1;
}
static int ck_set_phase(CKReader *r,const char *phase) {
    r->phase=phase;
    if(!ck_progress(r,"running","running",0))return ck_fail(r,"progress-write-failed");
    return 1;
}
#if defined(CK_DYNAMIC_READER_TESTING)
static void ck_test_pause_after_start(void) {
    const char *value=getenv("CK_DYNAMIC_READER_TEST_PAUSE_AFTER_START_MS");
    if(!value||!*value)return;
    char *end=NULL;unsigned long delay=strtoul(value,&end,10);
    if(*end||delay>30000)return;
#ifdef _WIN32
    Sleep((DWORD)delay);
#else
    struct timespec remaining={(time_t)(delay/1000),(long)(delay%1000)*1000000L};
    while(nanosleep(&remaining,&remaining)&&errno==EINTR){}
#endif
}
#endif
static int ck_record(CKReader *r,uint8_t kind,uint64_t off,const void *data,uint32_t size) {
    uint8_t h[13]; h[0]=kind; ck_put64(h+1,off); ck_put32(h+9,size);
    if(fwrite(h,1,sizeof(h),r->out)!=sizeof(h) || (size && fwrite(data,1,size,r->out)!=size))return ck_fail(r,"receipt-write-failed");
    return 1;
}
static int ck_read(CKReader *r,uint64_t off,uint32_t count,void *buffer) {
    if(r->failure)return 0;
    if(!count || !ck_within(off,count,0,r->size))return ck_fail(r,"read-out-of-bounds");
    if(r->reads>=CK_READS)return ck_fail(r,"read-count-budget");
    if(count>CK_BYTES-r->bytes)return ck_fail(r,"read-byte-budget");
    uint64_t now=ck_millis();if(now==UINT64_MAX||r->begin_ms==UINT64_MAX||now<r->begin_ms)return ck_fail(r,"clock-failed");
    if(now-r->begin_ms>=CK_SECONDS*1000)return ck_fail(r,"time-budget");
    if(r->crypt_size && off<r->crypt_offset+r->crypt_size && r->crypt_offset<off+count)return ck_fail(r,"encrypted-range");
#ifdef _WIN32
    if(_lseeki64(r->fd,(__int64)off,SEEK_SET)<0)return ck_fail(r,"image-read-failed");
    int n=_read(r->fd,buffer,count);
#else
    ssize_t n=pread(r->fd,buffer,count,(off_t)off);
#endif
    if(n<=0)return ck_fail(r,"image-read-failed");
    r->reads++;r->bytes+=(uint64_t)n;
    if(!ck_record(r,1,off,buffer,(uint32_t)n))return 0;
    return (uint32_t)n==count?1:ck_fail(r,"image-short-read");
}
static uint8_t *ck_alloc_read(CKReader *r,uint64_t off,uint64_t count) {
    if(!count || count>CK_BYTES || count>CK_BYTES-r->bytes) {ck_fail(r,"read-byte-budget");return NULL;}
    uint8_t *p=malloc((size_t)count); if(!p) {ck_fail(r,"allocation-failed");return NULL;}
    if(!ck_read(r,off,(uint32_t)count,p)) {free(p);return NULL;} return p;
}
static CKSection *ck_section(CKReader *r,const char *name) {
    CKSection *found=NULL;
    for(uint32_t i=0;i<r->section_count;i++)if(!strcmp(r->sections[i].name,name)) {
        if(found) {ck_fail(r,"ambiguous-section");return NULL;} found=&r->sections[i];
    }
    if(!found) {
        ck_fail(r,"missing-section");
    }
    return found;
}
static CKSection *ck_owner(CKReader *r,uint64_t vm,uint64_t count,const char *first,const char *second) {
    CKSection *found=NULL;
    for(uint32_t i=0;i<r->section_count;i++) {
        CKSection *s=&r->sections[i];
        if(!s->zero_fill&&(!strcmp(s->name,first)||(second&&!strcmp(s->name,second)))&&ck_within(vm,count,s->vm,s->size)) {
            if(found) {ck_fail(r,"ambiguous-pointer-section");return NULL;} found=s;
        }
    }
    if(!found) {
        ck_fail(r,"pointer-section-mismatch");
    }
    return found;
}
static int ck_read_vm(CKReader *r,uint64_t vm,uint32_t count,void *buffer,const char *first,const char *second) {
    CKSection *s=ck_owner(r,vm,count,first,second);return s&&ck_read(r,s->offset+vm-s->vm,count,buffer);
}
static int ck_string(CKReader *r,uint64_t vm,char *buffer,size_t cap,const char *first,const char *second,int require_nul) {
    CKSection *s=ck_owner(r,vm,1,first,second);if(!s)return 0;
    size_t n=(size_t)((s->vm+s->size-vm)<cap?s->vm+s->size-vm:cap);
    if(!ck_read(r,s->offset+vm-s->vm,(uint32_t)n,buffer))return 0;
    void *end=memchr(buffer,0,n);
    if(require_nul&&!end)return ck_fail(r,"unterminated-string");
    if(end)for(char *p=buffer;p<(char*)end;p++)if((unsigned char)*p<32||(unsigned char)*p>126||*p=='|')return ck_fail(r,"invalid-technical-string");
    buffer[n]=0; return 1;
}
static int ck_layout(CKReader *r) {
    uint8_t h[32];if(!ck_read(r,0,32,h))return 0;
    if(ck_u32(h)!=0xfeedfacf||ck_u32(h+4)!=0x100000c)return ck_fail(r,"unsupported-mach-o");
    if((ck_u32(h+8)&0xffffff)!=0)return ck_fail(r,"arm64e-unsupported");
    if(ck_u32(h+12)!=2&&ck_u32(h+12)!=6)return ck_fail(r,"unsupported-file-type");
    if(ck_u32(h+12)!=r->target->file_type)return ck_fail(r,"target-file-type");
    uint32_t ncmd=ck_u32(h+16),size=ck_u32(h+20);
    if(!ncmd||ncmd>4096||size>65536-32||size<8*ncmd||!ck_within(32,size,0,r->size))return ck_fail(r,"invalid-load-commands");
    r->header_size=32+(size_t)size;r->header=malloc(r->header_size);if(!r->header)return ck_fail(r,"allocation-failed");
    memcpy(r->header,h,32);if(!ck_read(r,32,size,r->header+32))return 0;
    size_t pos=32;int uuid=0,fixups=0,encryption=0,functions=0;
    for(uint32_t i=0;i<ncmd;i++) {
        if(pos+8>r->header_size)return ck_fail(r,"invalid-load-commands");
        uint8_t *p=r->header+pos;uint32_t cmd=ck_u32(p),len=ck_u32(p+4);
        if(len<8||len%8||len>r->header_size-pos)return ck_fail(r,"invalid-load-commands");
        if(cmd==0x19) {
            if(len<72||r->segment_count==CK_SEGMENTS)return ck_fail(r,"invalid-segment");
            uint32_t ns=ck_u32(p+64);if(ns>CK_SECTIONS-r->section_count||len!=72+(uint64_t)ns*80)return ck_fail(r,"invalid-section-count");
            if(!ck_name(p+8))return ck_fail(r,"invalid-segment-name");
            CKSegment *g=&r->segments[r->segment_count++];memcpy(g->name,p+8,16);
            g->vm=ck_u64(p+24);g->size=ck_u64(p+32);g->offset=ck_u64(p+40);g->file_size=ck_u64(p+48);
            if(g->size>UINT64_MAX-g->vm||g->file_size>g->size||!ck_within(g->offset,g->file_size,0,r->size))return ck_fail(r,"invalid-segment-bounds");
            for(uint32_t j=0;j<ns;j++) {
                uint8_t *q=p+72+j*80;CKSection *s=&r->sections[r->section_count++];
                if(!ck_name(q)||!ck_name(q+16))return ck_fail(r,"invalid-section-name");
                memcpy(s->name,q,16);memcpy(s->segment,q+16,16);s->vm=ck_u64(q+32);s->size=ck_u64(q+40);s->offset=ck_u32(q+48);s->flags=ck_u32(q+64);
                uint32_t type=s->flags&255;
                if(strcmp(s->segment,g->name)||!ck_within(s->vm,s->size,g->vm,g->size))return ck_fail(r,"invalid-section-bounds");
                if(ck_u32(q+52)>31||!ck_within(ck_u32(q+56),(uint64_t)ck_u32(q+60)*8,0,r->size))return ck_fail(r,"invalid-section-relocations");
                s->zero_fill=type==1||type==12||type==18;
                for(uint32_t k=0;k+1<r->section_count;k++) {CKSection *other=&r->sections[k];if(s->size&&other->size&&s->vm<other->vm+other->size&&other->vm<s->vm+s->size)return ck_fail(r,"overlapping-sections");}
                if(s->zero_fill)continue;
                if(!ck_within(s->offset,s->size,g->offset,g->file_size)||s->offset-g->offset!=s->vm-g->vm)return ck_fail(r,"invalid-section-mapping");
            }
        } else if(cmd==0x1b) { if(uuid++||len!=24)return ck_fail(r,"invalid-uuid");unsigned nonzero=0;for(unsigned j=8;j<24;j++)nonzero|=p[j];if(!nonzero)return ck_fail(r,"invalid-uuid"); }
        else if(cmd==0x2c||cmd==0x21) {
            if(encryption++||len!=24)return ck_fail(r,"invalid-encryption");
            uint64_t off=ck_u32(p+8),n=ck_u32(p+12);if(!ck_within(off,n,0,r->size))return ck_fail(r,"invalid-encryption");
            if(ck_u32(p+16)){r->crypt_offset=off;r->crypt_size=n;}
        } else if(cmd==0x26) {
            if(functions++||len!=16)return ck_fail(r,"invalid-function-starts");
            r->functions_offset=ck_u32(p+8);r->functions_size=ck_u32(p+12);
            if(!ck_within(r->functions_offset,r->functions_size,0,r->size))return ck_fail(r,"invalid-function-starts");
        } else if(cmd==0x80000034) { if(fixups++||len!=16)return ck_fail(r,"invalid-chained-fixups");if(ck_u32(p+12))return ck_fail(r,"chained-fixups-unsupported"); }
        pos+=len;
    }
    if(pos!=r->header_size||uuid!=1||!r->segment_count)return ck_fail(r,"invalid-load-commands");
    for(uint32_t i=0;i<r->segment_count;i++)for(uint32_t j=i+1;j<r->segment_count;j++) {
        CKSegment *a=&r->segments[i],*b=&r->segments[j];
        if((a->size&&b->size&&a->vm<b->vm+b->size&&b->vm<a->vm+a->size)||(a->file_size&&b->file_size&&a->offset<b->offset+b->file_size&&b->offset<a->offset+a->file_size))return ck_fail(r,"overlapping-segments");
    }
    return 1;
}
static size_t ck_name_cap(const CKTarget *target) {
    size_t cap=0;for(size_t i=0;i<target->count;i++) {size_t n=strlen(target->specs[i].owner)+1;if(n>cap)cap=n;}return cap;
}
static int ck_class(CKReader *r,uint64_t vm,int meta,uint8_t cls[40],uint8_t ro[72],char name[CK_TARGET_MAX_OWNER_BYTES+1]) {
    if(vm%8||!ck_read_vm(r,vm,40,cls,"__objc_data",NULL))return ck_fail(r,"invalid-class");
    uint64_t data=ck_u64(cls+32);if(data&~(CK_DATA_MASK|7))return ck_fail(r,"runtime-class-data");
    if(!ck_read_vm(r,data&CK_DATA_MASK,72,ro,"__objc_const",NULL))return 0;
    uint32_t flags=ck_u32(ro);if(flags&0xe0000000||(int)(flags&1)!=meta)return ck_fail(r,"invalid-class-ro");
    uint64_t name_vm=ck_u64(ro+24);CKSection *name_section=ck_owner(r,name_vm,1,"__objc_classname",NULL);if(!name_section)return 0;
    size_t cap=ck_name_cap(r->target);
    if(!ck_string(r,name_vm,name,cap,"__objc_classname",NULL,0))return 0;
    /* The appended terminator must not turn a missing source NUL into a match. */
    size_t actual=(size_t)((name_section->vm+name_section->size-name_vm)<cap?name_section->vm+name_section->size-name_vm:cap);
    if(!memchr(name,0,actual))name[0]=0;
    return 1;
}
static int ck_signed_add(CKReader *r,uint64_t base,int32_t delta,uint64_t *result) {
    if(delta<0){uint64_t d=(uint64_t)(-(int64_t)delta);if(d>base)return ck_fail(r,"relative-pointer-overflow");*result=base-d;}
    else {if((uint32_t)delta>UINT64_MAX-base)return ck_fail(r,"relative-pointer-overflow");*result=base+(uint32_t)delta;}return 1;
}
static int ck_methods(CKReader *r,const uint8_t ro[72],const char *owner,int meta,CKMethod *methods) {
    uint64_t vm=ck_u64(ro+32);uint8_t head[8];
    if(!vm)return 1;
    if(vm%4||!ck_read_vm(r,vm,8,head,"__objc_const","__objc_methlist"))return ck_fail(r,"invalid-method-list");
    uint32_t flags=ck_u32(head),count=ck_u32(head+4),small=flags>>31,stride=flags&65535;
    if(flags&~UINT32_C(0x8000ffff)||stride!=(small?12:24)||count>4096||(!small&&vm%8))return ck_fail(r,"unsupported-method-list");
    if(!count)return 1;
    CKSection *sec=ck_owner(r,vm+8,(uint64_t)count*stride,"__objc_const","__objc_methlist");if(!sec)return 0;
    uint8_t *entries=ck_alloc_read(r,sec->offset+vm+8-sec->vm,(uint64_t)count*stride);if(!entries)return 0;
    for(uint32_t i=0;i<count&&!r->failure;i++) {
        r->methods_scanned++;
        if((r->methods_scanned&1023u)==0&&!ck_progress(r,"running","running",0)) {ck_fail(r,"progress-write-failed");break;}
        uint8_t *e=entries+i*stride;uint64_t entry=vm+8+(uint64_t)i*stride,name,types,imp;
        if(small) {
            uint64_t slot;uint8_t raw[8];
            if(!ck_signed_add(r,entry,(int32_t)ck_u32(e),&slot)||slot%8||!ck_read_vm(r,slot,8,raw,"__objc_selrefs",NULL)) {ck_fail(r,"invalid-selector-reference");break;}
            name=ck_u64(raw);
            if(!ck_signed_add(r,entry+4,(int32_t)ck_u32(e+4),&types)||!ck_signed_add(r,entry+8,(int32_t)ck_u32(e+8),&imp))break;
        } else {name=ck_u64(e);types=ck_u64(e+8);imp=ck_u64(e+16);}
        char selector[257];if(!ck_string(r,name,selector,256,"__objc_methname","__cstring",1))break;
        for(size_t j=0;j<r->target->count;j++)if(methods[j].meta==meta&&!strcmp(methods[j].owner,owner)&&!strcmp(methods[j].selector,selector)) {
            if(methods[j].imp) {ck_fail(r,"method-ambiguous");break;}
            if(!types||imp%4||!ck_owner(r,imp,4,"__text",NULL)) {ck_fail(r,"invalid-method-target");break;}
            if(!ck_string(r,types,methods[j].abi,128,"__objc_methtype","__cstring",1))break;
            if(!methods[j].abi[0]) {ck_fail(r,"empty-method-abi");break;}
            methods[j].entry=entry;methods[j].imp=imp;
        }
    }
    free(entries);return !r->failure;
}
static int ck_code(CKReader *r,CKMethod *methods,const char **partial) {
    if(!r->functions_size||r->functions_size>2097152)return ck_fail(r,"function-starts-budget");
    uint8_t *table=ck_alloc_read(r,r->functions_offset,r->functions_size);if(!table)return 0;
    CKSegment *text=NULL;for(uint32_t i=0;i<r->segment_count;i++)if(!strcmp(r->segments[i].name,"__TEXT")) {if(text){free(table);return ck_fail(r,"ambiguous-text");}text=&r->segments[i];}
    if(!text){free(table);return ck_fail(r,"missing-text");}
    uint64_t address=text->vm,previous=0;size_t at=0;int terminated=0;
    while(at<r->functions_size&&!r->failure) {
        uint64_t delta=0;unsigned shift=0,n=0;uint8_t b;
        do {
            if(at>=r->functions_size||shift>=64){ck_fail(r,"invalid-function-starts");break;}
            b=table[at++];n++;if(shift==63&&(b&127)>1){ck_fail(r,"invalid-function-starts");break;}
            delta|=(uint64_t)(b&127)<<shift;shift+=7;
        }while(b&128);
        if(r->failure)break;
        if(n>1&&!b){ck_fail(r,"invalid-function-starts");break;}
        if(!delta){terminated=1;while(at<r->functions_size)if(table[at++]){ck_fail(r,"invalid-function-starts");break;}break;}
        if(delta>UINT64_MAX-address){ck_fail(r,"invalid-function-starts");break;}address+=delta;
        if(address%4||!ck_within(address,1,text->vm,text->file_size)){ck_fail(r,"invalid-function-starts");break;}
        for(size_t j=0;j<r->target->count;j++)if(methods[j].imp&&previous==methods[j].imp) {
            methods[j].length=address-previous;CKSection *s=ck_owner(r,previous,methods[j].length,"__text",NULL);
            if(!s||strcmp(s->segment,"__TEXT")){ck_fail(r,"function-section-mismatch");break;}
            methods[j].offset=s->offset+previous-s->vm;
        }
        previous=address;
    }
    free(table);if(r->failure)return 0;if(!terminated)return ck_fail(r,"invalid-function-starts");
    for(size_t j=0;j<r->target->count;j++)if(methods[j].imp) {
        if(!methods[j].length||methods[j].length>CK_METHOD_BYTES) {
            if(!*partial)*partial=methods[j].length?"function-byte-budget":"function-boundary-unavailable";
            continue;
        }
        uint8_t code[CK_METHOD_BYTES];if(!ck_read(r,methods[j].offset,(uint32_t)methods[j].length,code))return 0;
        char row[1024];int n=snprintf(row,sizeof(row),"%s|%s|%d|%llu|%llu|%llu|%llu|%s",methods[j].owner,methods[j].selector,methods[j].meta,(unsigned long long)methods[j].entry,(unsigned long long)methods[j].imp,(unsigned long long)methods[j].offset,(unsigned long long)methods[j].length,methods[j].abi);
        if(n<0||n>=(int)sizeof(row)||!ck_record(r,3,0,row,(uint32_t)n))return ck_fail(r,"receipt-write-failed");
    }
    return 1;
}
static int ck_collect(CKReader *r) {
    if(!ck_set_phase(r,"layout")||!ck_layout(r))return 0;
    if(!ck_set_phase(r,"classlist"))return 0;
    CKSection *list=ck_section(r,"__objc_classlist");if(!list||list->zero_fill||!list->size||list->size%8||list->vm%8)return ck_fail(r,"invalid-class-list");
    uint8_t *slots=ck_alloc_read(r,list->offset,list->size);if(!slots)return 0;
    typedef struct {const char *name;uint8_t cls[40],ro[72];unsigned found;} CKOwner;
    CKOwner owners[CK_TARGET_MAX_METHODS];memset(owners,0,sizeof(owners));size_t owner_count=0;
    CKMethod methods[CK_TARGET_MAX_METHODS];memset(methods,0,sizeof(methods));
    for(size_t i=0;i<r->target->count;i++) {
        const CKSpec *spec=&r->target->specs[i];
        methods[i].owner=spec->owner;methods[i].selector=spec->selector;methods[i].meta=spec->meta;
        size_t j=0;while(j<owner_count&&strcmp(owners[j].name,spec->owner))j++;
        if(j==owner_count)owners[owner_count++].name=spec->owner;
    }
    uint8_t cls[40],ro[72];char name[CK_TARGET_MAX_OWNER_BYTES+1];
    for(uint64_t i=0;i<list->size;i+=8) {
        if(!ck_class(r,ck_u64(slots+i),0,cls,ro,name))break;
        r->classes_scanned++;
        if((r->classes_scanned&1023u)==0&&!ck_progress(r,"running","running",0)) {ck_fail(r,"progress-write-failed");break;}
        for(size_t j=0;j<owner_count;j++)if(!strcmp(owners[j].name,name)) {
            if(owners[j].found++){ck_fail(r,"class-ambiguous");break;}
            memcpy(owners[j].cls,cls,40);memcpy(owners[j].ro,ro,72);
        }
        if(r->failure)break;
    }
    free(slots);if(r->failure)return 0;
    if(!ck_set_phase(r,"methods"))return 0;
    int missing_owner=0,missing_method=0,any_method=0;
    for(size_t i=0;i<owner_count;i++) {
        CKOwner *owner=&owners[i];if(!owner->found){missing_owner=1;continue;}
        int need_meta=0,need_instance=0;
        for(size_t j=0;j<r->target->count;j++)if(!strcmp(owner->name,methods[j].owner)) {
            if(methods[j].meta)need_meta=1;else need_instance=1;
        }
        if(need_meta) {
            if(!ck_class(r,ck_u64(owner->cls),1,cls,ro,name)||strcmp(name,owner->name))return ck_fail(r,"metaclass-owner-mismatch");
            if(!ck_methods(r,ro,owner->name,1,methods))return 0;
        }
        if(need_instance&&!ck_methods(r,owner->ro,owner->name,0,methods))return 0;
    }
    for(size_t j=0;j<r->target->count;j++)if(!methods[j].imp)missing_method=1;else any_method=1;
    const char *partial=NULL;
    if(any_method&&!ck_code(r,methods,&partial))return 0;
    if(!ck_set_phase(r,"receipt"))return 0;
    uint8_t *again=ck_alloc_read(r,0,r->header_size);if(!again)return 0;
    int equal=!memcmp(again,r->header,r->header_size);free(again);CK_STAT after;
    if(!equal||CK_FSTAT(r->fd,&after)||after.st_size!=r->initial.st_size||after.st_ino!=r->initial.st_ino||after.st_mtime!=r->initial.st_mtime||after.st_ctime!=r->initial.st_ctime)return ck_fail(r,"image-changed");
#if defined(__APPLE__)
    if(after.st_mtimespec.tv_nsec!=r->initial.st_mtimespec.tv_nsec||after.st_ctimespec.tv_nsec!=r->initial.st_ctimespec.tv_nsec)return ck_fail(r,"image-changed");
#elif !defined(_WIN32)
    if(after.st_mtim.tv_nsec!=r->initial.st_mtim.tv_nsec||after.st_ctim.tv_nsec!=r->initial.st_ctim.tv_nsec)return ck_fail(r,"image-changed");
#endif
    return partial?ck_fail(r,partial):missing_owner?ck_fail(r,"class-not-found"):missing_method?ck_fail(r,"method-not-found"):1;
}
int main(int argc,char **argv) {
    if(argc==2&&!strcmp(argv[1],"--self-check")) {
#if defined(_WIN32)
        if(_setmode(_fileno(stdout),O_BINARY)<0)return 2;
#endif
        return fputs("CK_PRIVATE_READER_SELF_CHECK_V1\n",stdout)<0||fflush(stdout)?2:0;
    }
    if(argc!=4&&argc!=5){fputs("usage: ck-private-reader IMAGE RECEIPT PROGRESS_JSON [TARGET_ID]\n",stderr);return 2;}
    const CKTarget *target=&ck_targets[0];
    if(argc==5) {
        target=NULL;for(size_t i=0;i<CK_TARGET_COUNT;i++)if(!strcmp(argv[4],ck_targets[i].id)){target=&ck_targets[i];break;}
        if(!target){fputs("unknown-target\n",stderr);return 2;}
    }
    CKReader r;memset(&r,0,sizeof(r));r.fd=-1;r.begin_ms=ck_millis();r.progress_path=argv[3];r.phase="starting";
    r.target=target;
    if(!ck_progress(&r,"running","running",0)){fputs("progress-create-failed\n",stderr);return 2;}
#if defined(CK_DYNAMIC_READER_TESTING)
    ck_test_pause_after_start();
#endif
    if(!ck_set_phase(&r,"image-open")){fputs("progress-write-failed\n",stderr);return 2;}
    r.fd=CK_OPEN(argv[1],O_RDONLY|O_BINARY);if(r.fd<0){ck_progress(&r,"error","image-open-failed",0);fputs("image-open-failed\n",stderr);return 2;}
    if(CK_FSTAT(r.fd,&r.initial)||r.initial.st_size<0||(r.initial.st_mode&S_IFMT)!=S_IFREG){CK_CLOSE(r.fd);ck_progress(&r,"error","invalid-image-file",0);fputs("invalid-image-file\n",stderr);return 2;}
    r.size=(uint64_t)r.initial.st_size;
    r.out=fopen(argv[2],"wbx");if(!r.out){CK_CLOSE(r.fd);r.phase="finished";ck_progress(&r,"error","receipt-create-failed",0);fputs("receipt-create-failed\n",stderr);return 2;}
    int ok=fwrite("CKDYN01\0",1,8,r.out)==8&&ck_record(&r,4,r.size,NULL,0);
    if(ok&&argc==5) {
        char profile[160];int n=snprintf(profile,sizeof(profile),"%s|%s",target->id,target->digest);
        ok=n>0&&(size_t)n<sizeof(profile)&&ck_record(&r,5,0,profile,(uint32_t)n);
    }
    ok=ok&&ck_collect(&r);
    const char *status=ok?"complete":r.failure?r.failure:"receipt-write-failed";
    int saved=ck_record(&r,2,0,status,(uint32_t)strlen(status));free(r.header);CK_CLOSE(r.fd);
    if(fclose(r.out))saved=0;
    if(!saved)status="receipt-write-failed";
    int complete=ok&&saved;
    const char *state=complete?"complete":!strcmp(status,"image-open-failed")||!strcmp(status,"invalid-image-file")||!strcmp(status,"image-read-failed")||!strcmp(status,"image-short-read")||!strcmp(status,"allocation-failed")||!strcmp(status,"clock-failed")||!strcmp(status,"receipt-write-failed")||!strcmp(status,"progress-write-failed")?"error":"partial";
    r.phase="finished";
    if(!ck_progress(&r,state,status,complete)){fputs("progress-write-failed\n",stderr);return 2;}
    return complete?0:1;
}
