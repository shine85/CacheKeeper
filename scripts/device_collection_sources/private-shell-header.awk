# Only the bounded 64-bit Mach-O header is materialized here.
function fail(s) { print "HEADER_ERROR " s > "/dev/stderr"; bad=1; exit 2 }
function u32(p) { return b[p]+b[p+1]*256+b[p+2]*65536+b[p+3]*16777216 }
function u64(p, h) { h=u32(p+4); if(h>2097151)fail("integer-range"); return u32(p)+h*4294967296 }
function name(p, s,i) {s="";for(i=0;i<16&&b[p+i];i++)s=s sprintf("%c",b[p+i]);return s}
function bounds(o,n) { return o>=0&&n>=0&&o<=size&&n<=size-o }
{ for(i=1;i<=NF;i++)b[bytes++]=$i+0 }
END {
 if(bad)exit 2;
 if(bytes<32||u32(0)!=4277009103||u32(4)!=16777228||u32(8)!=0||u32(12)!=filetype)fail("architecture-or-type");
 count=u32(16); total=32+u32(20);
 if(count<1||count>2048||total!=bytes||bytes>65536)fail("command-bounds");
 p=32;
 for(c=0;c<count;c++) {
  cmd=u32(p);len=u32(p+4);if(len<8||len%8||p+len>total)fail("command-bounds");
  if(cmd==27){if(len!=24||uuid++)fail("uuid");}
  if(cmd==2147483700){if(len!=16||cf++)fail("chained-command");o=u32(p+8);n=u32(p+12);if(!bounds(o,n)||n>8388608||(n&&n<28))fail("chained-bounds");if(n)printf("CHAIN %.0f %.0f\n",o,n)}
  if(cmd==33||cmd==44){if(len<20)fail("crypt-command");if(u32(p+16)&&u32(p+12)){o=u32(p+8);n=u32(p+12);if(!bounds(o,n))fail("crypt-bounds");printf("CRYPT %.0f %.0f\n",o,n)}}
  if(cmd==38){if(len!=16||fs++)fail("function-command");o=u32(p+8);n=u32(p+12);if(!bounds(o,n)||n<1||n>8388608)fail("function-bounds");printf("FUNCTION %.0f %.0f\n",o,n)}
  if(cmd==25){
   if(len<72)fail("segment-command");sv=u64(p+24);vs=u64(p+32);so=u64(p+40);sn=u64(p+48);sc=u32(p+64);sg=name(p+8);
   if(sn>vs||!bounds(so,sn)||sc>512||72+sc*80!=len)fail("segment-bounds");
   printf("SEGMENT %s %.0f %.0f %.0f %.0f\n",sg,sv,vs,so,sn);
   for(j=0;j<sc;j++){q=p+72+j*80;nm=name(q);sm=name(q+16);v=u64(q+32);n=u64(q+40);o=u32(q+48);flags=u32(q+64)%256;
    if(sm!=sg||v<sv||n>vs-(v-sv))fail("section-vm");
    if(flags!=1&&flags!=12&&flags!=18&&n){if(!bounds(o,n)||o<so||n>sn-(o-so)||o-so!=v-sv)fail("section-file");
     if(nm~/^__objc_/||nm=="__text"||nm=="__cstring")printf("SECTION %s %.0f %.0f %.0f %s\n",nm,v,o,n,sg);
    }
   }
  }
  p+=len;
 }
 if(p!=total||uuid!=1)fail("incomplete-header");
}
