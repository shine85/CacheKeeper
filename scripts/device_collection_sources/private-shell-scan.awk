# Streaming technical-section matcher. Pointers are paired uint32 words, exact up to 2^53.
function fail(s){print "SCAN_ERROR " s > "/dev/stderr";bad=1;exit 2}
function byte(v) {
 if(mode=="names") {
  # A precomputed prefix automaton also accepts linker suffix-shared strings.
  # Input work is constant per byte; all failure links are resolved at startup.
  if(v==0){for(k=1;k<=terminal_count[state];k++){text=terminal_name[state,k];printf("%.0f %s %s00\n",base+pos-length(text),text,wantedhex[text])}state=0}
  else state=(v in alphabet)?transition[state,v]:0
 } else if(mode=="functions") {
  if(done){if(v)fail("function-trailing");return}
  if(v==0&&factor==1){done=1;return}
  value+=(v%128)*factor;
  if(value>9007199254740991||factor>4398046511104)fail("uleb-overflow");
  if(v>=128){factor*=128;return}
  if(factor>1&&v==0)fail("uleb-noncanonical");
  if(value<=0||address+value<=address||address+value>=textend||(address+value)%4)fail("function-address");
  nextaddr=address+value;if(address in wanted)printf("%.0f %.0f\n",address,nextaddr);
  address=nextaddr;value=0;factor=1;
 }
}
BEGIN {
 for(i=32;i<127;i++){chars[i]=sprintf("%c",i);code[chars[i]]=i;hexes[i]=sprintf("%02x",i)}
 split(want,items,"|");prefixid[""]=0;prefixtext[0]="";states=1
 for(i in items)if(items[i]!=""){
  wanted[items[i]]=1;hex=""
  for(j=1;j<=length(items[i]);j++){p=substr(items[i],1,j);if(!(p in prefixid)){prefixid[p]=states;prefixtext[states++]=p}v=code[substr(items[i],j,1)];alphabet[v]=1;hex=hex hexes[v]}
  wantedhex[items[i]]=hex
 }
 if(mode=="names")for(s=0;s<states;s++){
  p=prefixtext[s]
  for(w in wanted)if(length(w)<=length(p)&&substr(p,length(p)-length(w)+1)==w)terminal_name[s,++terminal_count[s]]=w
  for(v in alphabet){q=p chars[v];while(!(q in prefixid))q=substr(q,2);transition[s,v]=prefixid[q]}
 }
 if(mapfile!="")while((getline row < mapfile)>0){split(row,a," ");wanted[a[1]]=a[2]}
 close(mapfile);factor=1;address=base;state=0;
}
{
 for(i=1;i<=NF;i++) {
  v=$i+0;
  if(mode=="names" && pos+4<=total) {
   # Repeated non-NUL words reuse the exact automaton transition. The bounded
   # cache never skips bytes, terminators, matching offsets or full-size checks.
   original=v;key=state SUBSEP v;
   if(key in word_transition){state=word_transition[key];pos+=4;continue}
   b0=v%256;v=int(v/256);b1=v%256;v=int(v/256);b2=v%256;b3=int(v/256);
   reusable=(b0 && b1 && b2 && b3);
   byte(b0);pos++;byte(b1);pos++;byte(b2);pos++;byte(b3);pos++;
   if(reusable && word_cache_count<4096){word_transition[key]=state;word_cache_count++}
  }
  else if(mode=="names"||mode=="functions") {for(j=0;j<4&&pos<total;j++){byte(v%256);v=int(v/256);pos++}}
  else {
   if(words%2==0)lo=v;else if(v<=2097151){key=(mask?int(lo/8)*8:lo)+v*4294967296;
    if(key in wanted){off=(words-1)*4-delta;if(off>=0&&off+extent<=total)printf("%.0f %.0f %s\n",base+off,key,wanted[key])}
   }
   words++;
  }
 }
}
END {if(bad)exit 2;if(mode=="names"||mode=="functions"){if(pos!=total)exit 2;if(mode=="functions"&&(!done||factor!=1))exit 2}else if(words*4!=total)exit 2}
