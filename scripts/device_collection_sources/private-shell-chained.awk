# New file. Apple dyld fd8d0c4d: only PTR_64(2)/PTR_64_OFFSET(6) rebase.
# Metadata and one page at a time; no IEEE-double conversion of packed uint64.
function ckfail(s){print "CHAIN_ERROR " s > "/dev/stderr";bad=1;exit 2}
function cu16(p){return cb[p]+cb[p+1]*256}
function cu32(p){return cu16(p)+cu16(p+2)*65536}
function cu64(p,h){h=cu32(p+4);if(h>2097151)ckfail("integer-range");return cu32(p)+h*4294967296}
function cbytehex(v,s,k){s="";for(k=0;k<4;k++){s=s sprintf("%02x",v%256);v=int(v/256)}return s}
function pagefinish(  at,lo,hi,nxt,target,bind,off,key,raw,limit,relative,begin,bytes,proof,overlap){
 delete decoded;delete bindings
 if(pagebase in cpstart){
 at=cpstart[pagebase]
 while(1){
  if(at%4||at<0||at+8>cpextent[pagebase])ckfail("page-bounds")
  lo=cword[at/4];hi=cword[at/4+1];bind=(hi>=2147483648);nxt=int(hi/524288)%4096*4
  if(bind){if(hi%524288)ckfail("bind-reserved");target=-1}
  else{if(int(hi/4096)%128)ckfail("rebase-reserved");if(int(hi/16)%256)ckfail("tagged-unsupported");target=lo+(hi%16)*4294967296;if(cpformat[pagebase]==6)target+=imagebase}
  if(nxt&&(nxt<4||at+nxt+8>cpextent[pagebase]))ckfail("next-bounds")
  off=pagebase+at
  if(mode=="proof"){
   printf("NODE %.0f %.0f %d\n",off,target,bind)
   raw=cbytehex(lo) cbytehex(hi)
   if(bytes&&off>begin+bytes){printf("RANGE %.0f %.0f %s\n",begin,bytes,proof);bytes=0}
   if(!bytes){begin=off;proof=raw;bytes=8}
   else{overlap=begin+bytes-off;if(overlap&&substr(proof,length(proof)-overlap*2+1)!=substr(raw,1,overlap*2))ckfail("overlap-conflict");proof=proof substr(raw,overlap*2+1);bytes+=8-overlap}
  }
  decoded[at]=target;bindings[at]=bind
  if(!nxt)break
  at+=nxt
 }
 if(mode=="proof"&&bytes)printf("RANGE %.0f %.0f %s\n",begin,bytes,proof)
 }
 if(mode!="scan")return
 limit=total-(pagebase-readbase);if(limit>pagesize)limit=pagesize
 for(at=0;at+8<=limit;at+=8){
  off=pagebase+at;if(off<sectionoff||off+8>sectionoff+sectionlen)continue
  if(at in decoded){if(bindings[at])continue;target=decoded[at]}
  else{lo=cword[at/4];hi=cword[at/4+1];if(hi>2097151)continue;target=lo+hi*4294967296}
  key=mask?int(target/8)*8:target
  if(key in wanted){relative=off-sectionoff-delta;if(relative>=0&&relative+extent<=sectionlen)printf("%.0f %.0f %s\n",base+relative,key,wanted[key])}
 }
}
BEGIN{
 if(mode!="starts"){
  while((getline row < plan)>0){split(row,a," ");if(a[1]=="PAGE"){cpstart[a[2]]=a[5];cpextent[a[2]]=a[3];cpformat[a[2]]=a[4]}}
  close(plan)
  if(mapfile!="")while((getline row < mapfile)>0){split(row,a," ");wanted[a[1]]=a[2]}close(mapfile)
  pagebase=readbase
 }else{
  while((getline row < layout)>0){split(row,a," ");if(a[1]=="SEGMENT"){sgvm[segments]=a[3];sgsize[segments]=a[4];sgoff[segments]=a[5];sgfile[segments]=a[6];if(a[2]=="__TEXT"&&a[5]==0){imagebase=a[3];texts++}segments++}}
  close(layout)
 }
}
{
 for(i=1;i<=NF;i++){
  if(mode=="starts")cb[nbytes++]=$i+0
  else{
   if(pos&&pos%pagesize==0){pagefinish();delete cword;pagebase=readbase+pos}
   cword[(pos%pagesize)/4]=$i+0;pos+=4
  }
 }
}
END{
 if(bad)exit 2
 if(mode!="starts"){if(pos!=total)ckfail("read-length");pagefinish();exit}
 if(nbytes<28||nbytes>8388608||cu32(0)||cu32(24))ckfail("header")
 st=cu32(4);im=cu32(8);sy=cu32(12);ct=cu32(16);fmt=cu32(20)
 width=fmt==1?4:(fmt==2?8:(fmt==3?16:0))
 if(!width||st<28||st%4||st+4>nbytes||im<28||im>nbytes||ct*width>nbytes-im||sy<28||sy>nbytes)ckfail("offsets")
 count=cu32(st);if(count!=segments||count>2048||st+4+count*4>nbytes||texts!=1)ckfail("segments")
 for(s=0;s<count;s++){
  rel=cu32(st+4+s*4);if(!rel)continue
  at=st+rel;if(at<st+4+count*4||at+22>nbytes)ckfail("segment-bounds")
  len=cu32(at);ps=cu16(at+4);pf=cu16(at+6);so=cu64(at+8);max=cu32(at+16);pc=cu16(at+20)
  if(len<22+pc*2||len%2||len>nbytes-at||at+len>im||at+len>sy)ckfail("segment-bounds")
  for(t in starts)if(at<ends[t]&&starts[t]<at+len)ckfail("segment-overlap")
  starts[s]=at;ends[s]=at+len
  if(pf!=2&&pf!=6)ckfail("pointer-format-unsupported")
  if((ps!=4096&&ps!=16384)||max||so!=sgvm[s]-imagebase||so%ps||pc>int((sgsize[s]+ps-1)/ps))ckfail("segment-mapping")
  printf("SEG %.0f %.0f %.0f %.0f\n",sgoff[s],sgfile[s],ps,pf)
  for(p=0;p<pc;p++){
   first=cu16(at+22+p*2);if(first==65535)continue
   if(first>=32768)ckfail("multi-start-unsupported")
   ext=sgfile[s]-p*ps;if(ext>ps)ext=ps
   if(first%4||first+8>ext)ckfail("page-bounds")
   printf("PAGE %.0f %.0f %.0f %.0f\n",sgoff[s]+p*ps,ext,pf,first)
  }
 }
}
