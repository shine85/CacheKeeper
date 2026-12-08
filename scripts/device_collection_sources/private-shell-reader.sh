#!/usr/bin/env bash
# Bounded streaming metadata search, using tools already present on the phone.
set -euo pipefail
set +x
set +v
export LC_ALL=C
profile=@PROFILE@
digest=@DIGEST@
filetype=@FILETYPE@
owners=@OWNERS@
selectors=@SELECTORS@
[[ $# == 3 && $3 == "$profile" && -f $1 && ! -L $1 && -d $2 && ! -L $2 ]] || exit 2
binary=$1 output=$2
receipt="$output/receipt.txt"
[[ ! -e $receipt ]] || exit 2
: > "$receipt"
scan_bytes=0 export_bytes=0 body_bytes=0 started=$SECONDS partial=0 terminal=0
record_count=0
scratch=$(mktemp -d "$output/.scan-XXXXXXXX")
finish() {
 local rc=$?
 trap - EXIT
 if ((terminal==0)); then printf 'STATUS|interrupted-or-command-failed\n' >> "$receipt"; fi
 printf 'BUDGET|%s|%s\n' "$scan_bytes" "$export_bytes" >> "$receipt"
 rm -rf -- "$scratch"
 return "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
fail(){ printf 'STATUS|%s\n' "$1" >> "$receipt";terminal=1;exit 1; }
# Reserve the terminal and BUDGET records within the consumer's 100000-line cap.
record(){ ((record_count<99998))||fail receipt-record-budget;record_count=$((record_count+1)); }
gap(){ record;printf 'GAP|%s\n' "$1" >> "$receipt";partial=1; }
for tool in od awk dd base64 sha256sum stat timeout tr wc cp cmp; do command -v "$tool" >/dev/null || fail "missing-tool-$tool"; done
size=$(stat -c %s "$binary")
before=$(stat -c '%d:%i:%s:%y:%z' "$binary")
[[ $size =~ ^[0-9]+$ ]] || fail image-size
record;printf 'CKSHELL|1|%s|%s|%s\n' "$profile" "$digest" "$size" >> "$receipt"
cat > "$scratch/header.awk" <<'CK_HEADER_AWK'
@HEADER_AWK@
CK_HEADER_AWK
cat > "$scratch/scan.awk" <<'CK_SCAN_AWK'
@SCAN_AWK@
CK_SCAN_AWK
cat > "$scratch/chained.awk" <<'CK_CHAIN_AWK'
@CHAIN_AWK@
CK_CHAIN_AWK
cat > "$scratch/methods" <<'CK_METHODS'
@METHODS@
CK_METHODS
declare -A section_vm=() section_off=() section_size=() section_segment=() retained=() hex_cache=()
declare -A requested=() owner_kind=()
declare -A chain_value=() chain_bind=() chain_loaded=()
declare -a chain_segments=()
while IFS='|' read -r owner selector isclass;do requested["$owner|$selector|$isclass"]=1;owner_kind["$owner|$isclass"]=1;done < "$scratch/methods"
declare -a crypts=()
check(){
 local off=$1 len=$2 co cn
 ((SECONDS-started<180)) || fail deadline
 ((off>=0&&len>0&&off<=size&&len<=size-off)) || fail range-bounds
 ((scan_bytes+len<=@SCAN_LIMIT@)) || fail scan-budget
 for row in "${crypts[@]}"; do read -r co cn <<< "$row"; ((off>=co+cn||off+len<=co)) || fail encrypted-range; done
 scan_bytes=$((scan_bytes+len))
}
fetch(){ check "$1" "$2"; timeout 20 dd if="$binary" bs=65536 iflag=skip_bytes,count_bytes skip="$1" count="$2" status=none > "$scratch/raw" || fail image-read; [[ $(wc -c < "$scratch/raw") == "$2" ]] || fail short-read; }
retain_large(){
 local off=$1 len=$2 key="$1:$2" sha
 [[ -z ${retained[$key]+x} ]] || return 0
 ((export_bytes+len<=8388608)) || fail export-budget
 fetch "$off" "$len"
 sha=$(sha256sum "$scratch/raw");sha=${sha%% *}
 record;printf 'RANGE|%s|%s|%s|' "$off" "$len" "$sha" >> "$receipt"
 base64 < "$scratch/raw" | tr -d '\r\n' >> "$receipt"
 printf '\n' >> "$receipt"
 retained[$key]=1;export_bytes=$((export_bytes+len))
}
hexwords(){
 local text=$1 at piece
 words_value=()
 for ((at=0;at<${#text};at+=8));do
  piece=${text:at:8};while ((${#piece}<8));do piece+='00';done
  words_value+=("$((16#${piece:6:2}${piece:4:2}${piece:2:2}${piece:0:2}))")
 done
}
hexread(){
 local key="$1:$2" actual
 if [[ -n ${hex_cache[$key]+x} ]];then hex_value=${hex_cache[$key]};return;fi
 check "$1" "$2"
 hex_value=$(od -An -v -tx1 -j "$1" -N "$2" "$binary")||fail image-read
 hex_value=${hex_value//[[:space:]]/}
 ((${#hex_value}==$2*2))||fail short-read
 hex_cache[$key]=$hex_value
}
retain_hex(){
 local off=$1 len=$2 text=$3 key="$1:$2"
 [[ -z ${retained[$key]+x} ]]||return 0
 ((export_bytes+len<=8388608))||fail export-budget
 ((${#text}==len*2))||fail hex-length
 record;printf 'HEX|%s|%s|%s\n' "$off" "$len" "$text" >> "$receipt"
 retained[$key]=1;hex_cache[$key]=$text;export_bytes=$((export_bytes+len))
}
retain(){ hexread "$1" "$2";retain_hex "$1" "$2" "$hex_value"; }
words(){ read -r -a words_value <<< "$(od -An -v -tu4 "$scratch/raw" | tr '\n' ' ')"; }
chain_page(){
 local off=$1 row so sn ps pf page length kind node a b
 for row in "${chain_segments[@]}";do
  read -r so sn ps pf <<< "$row"
  ((off>=so&&off+8<=so+sn))||continue
  page=$((so+(off-so)/ps*ps));length=$ps;((page+length<=so+sn))||length=$((so+sn-page))
  [[ -z ${chain_loaded[$page]+x} ]]||return 0
  fetch "$page" "$length"
  od -An -v -tu4 "$scratch/raw" | awk -v mode=proof -v plan="$scratch/chains" -v imagebase="$text_base" -v readbase="$page" -v pagesize="$ps" -v total="$length" -f "$scratch/chained.awk" > "$scratch/proof" || fail invalid-chained-page
  while read -r kind node a b;do
   case $kind in
    NODE) chain_value[$node]=$a;chain_bind[$node]=$b;;
    RANGE) retain_hex "$node" "$a" "$b";;
    *) fail chained-proof-record;;
   esac
  done < "$scratch/proof"
  chain_loaded[$page]=1;return 0
 done
 return 0
}
pointer(){
 local at=$1 low=${words_value[$1]} high=${words_value[$(($1+1))]} off=$((words_offset+$1*4))
 if [[ -n ${chain_off:-} ]];then
  chain_page "$off"
  if [[ -n ${chain_value[$off]+x} ]];then ((chain_bind[$off]==0))||fail chained-bind-unsupported;value=${chain_value[$off]};return;fi
 fi
 ((high<=2097151)) || fail pointer-range; value=$((low+high*4294967296))
}
map(){
 local vm=$1 length=$2 allowed=$3 name matches=0
 for name in $allowed; do
  [[ -n ${section_vm[$name]+x} ]] || continue
  if ((vm>=section_vm[$name]&&vm-section_vm[$name]<=section_size[$name]&&length<=section_size[$name]-(vm-section_vm[$name]))); then
   mapped=$((section_off[$name]+vm-section_vm[$name]));available=$((section_size[$name]-(vm-section_vm[$name])));matches=$((matches+1))
  fi
 done
 ((matches==1)) || fail pointer-section
}
readvm(){ map "$1" "$2" "$3";words_offset=$mapped;retain "$mapped" "$2";hexwords "$hex_value"; }
stringvm(){
 local vm=$1 maximum=$2 allowed=$3 off length byte oct
 map "$vm" 1 "$allowed";off=$mapped;length=$available;((length<=maximum))||length=$maximum
 hexread "$off" "$length"
 local rawhex=$hex_value at
 text_value='';length=0
 for ((at=0;at<${#rawhex};at+=2));do byte=$((16#${rawhex:at:2}));length=$((length+1));((byte!=0))||break;((byte>=32&&byte<127))||fail invalid-string;printf -v oct '\\%03o' "$byte";printf -v oct '%b' "$oct";text_value+=$oct;done
 ((byte==0&&length>1))||fail unterminated-string
 retain_hex "$off" "$length" "${rawhex:0:length*2}"
}
scan(){
 local name=$1 mode=$2 want=$3 mapfile=$4 delta=$5 extent=$6 mask=$7 off len vm count row so sn ps pf begin end scan_started
 local -a pipeline_status
 [[ -n ${section_off[$name]+x} ]] || fail missing-section
 off=${section_off[$name]};len=${section_size[$name]};vm=${section_vm[$name]}
 if [[ $mode == pointers && -n ${chain_off:-} ]];then
  begin=$off;end=$((off+len));ps=4096
  for row in "${chain_segments[@]}";do
   read -r so sn ps pf <<< "$row"
   if ((off>=so&&off+len<=so+sn));then begin=$((so+(off-so)/ps*ps));end=$((so+((off+len-so+ps-1)/ps)*ps));((end<=so+sn))||end=$((so+sn));break;fi
  done
  check "$begin" "$((end-begin))"
  scan_started=$SECONDS
  timeout 90 dd if="$binary" bs=65536 iflag=skip_bytes,count_bytes skip="$begin" count="$((end-begin))" status=none | od -An -v -tu4 | awk -v mode=scan -v plan="$scratch/chains" -v imagebase="$text_base" -v readbase="$begin" -v pagesize="$ps" -v total="$((end-begin))" -v sectionoff="$off" -v sectionlen="$len" -v mapfile="$mapfile" -v base="$vm" -v delta="$delta" -v extent="$extent" -v mask="$mask" -f "$scratch/chained.awk" > "$scratch/$name.matches" || {
   pipeline_status=("${PIPESTATUS[@]}")
   printf 'SCAN_PIPELINE section=%s mode=chained timeout_dd=%s od=%s awk=%s elapsed=%s\n' "$name" "${pipeline_status[0]}" "${pipeline_status[1]}" "${pipeline_status[2]}" "$((SECONDS-scan_started))" >&2 || :
   fail chained-scan-failed
  }
 else
  check "$off" "$len"
  scan_started=$SECONDS
  timeout 90 dd if="$binary" bs=65536 iflag=skip_bytes,count_bytes skip="$off" count="$len" status=none | od -An -v -tu4 | awk -v mode="$mode" -v want="$want" -v mapfile="$mapfile" -v base="$vm" -v total="$len" -v delta="$delta" -v extent="$extent" -v mask="$mask" -f "$scratch/scan.awk" > "$scratch/$name.matches" || {
   pipeline_status=("${PIPESTATUS[@]}")
   printf 'SCAN_PIPELINE section=%s mode=%s timeout_dd=%s od=%s awk=%s elapsed=%s\n' "$name" "$mode" "${pipeline_status[0]}" "${pipeline_status[1]}" "${pipeline_status[2]}" "$((SECONDS-scan_started))" >&2 || :
   fail scan-failed
  }
 fi
 count=$(wc -l < "$scratch/$name.matches")
 record;printf 'SCAN|%s|%s|%s|-|%s\n' "$name" "$off" "$len" "$count" >> "$receipt"
 printf '%s\t%s\t%s\n' "$name" "$((SECONDS-started))" "$scan_bytes" >> "$output/progress.tsv"
}
retain 0 32;fetch 0 32;words
((words_value[0]==4277009103))||fail macho-magic
header_size=$((32+words_value[5]));((header_size<=65536&&header_size>=32))||fail header-budget
retain 0 "$header_size";fetch 0 "$header_size";cp "$scratch/raw" "$scratch/header.before"
record;printf 'SCAN|header|0|%s|-|0\n' "$header_size" >> "$receipt"
od -An -v -tu1 "$scratch/raw" | awk -v size="$size" -v filetype="$filetype" -f "$scratch/header.awk" > "$scratch/layout" || fail invalid-header
while read -r kind name a b c d;do
 case $kind in
  SECTION) [[ -z ${section_vm[$name]+x} ]]||fail ambiguous-section;section_vm[$name]=$a;section_off[$name]=$b;section_size[$name]=$c;section_segment[$name]=$d;;
  CRYPT) crypts+=("$name $a");;
  FUNCTION) function_off=$name;function_size=$a;;
  CHAIN) chain_off=$name;chain_size=$a;;
  SEGMENT) if [[ $name == __TEXT ]];then text_base=$a;text_size=$b;fi;;
 esac
done < "$scratch/layout"
if [[ -n ${chain_off:-} ]];then
 retain_large "$chain_off" "$chain_size"
 od -An -v -tu1 "$scratch/raw" | awk -v mode=starts -v layout="$scratch/layout" -f "$scratch/chained.awk" > "$scratch/chains" || fail invalid-chained-starts
 while read -r kind a b c d;do [[ $kind != SEG ]]||chain_segments+=("$a $b $c $d");done < "$scratch/chains"
fi
for name in __objc_classname __objc_const __objc_data __objc_classlist __objc_methname;do [[ -n ${section_off[$name]+x} ]]||fail missing-section;done
((section_vm[__objc_const]%8==0&&section_size[__objc_const]%8==0&&section_vm[__objc_data]%8==0&&section_size[__objc_data]%8==0&&section_vm[__objc_classlist]%8==0&&section_size[__objc_classlist]%8==0))||fail metadata-alignment
scan __objc_classname names "$owners" '' 0 0 0
scan __objc_const pointers '' "$scratch/__objc_classname.matches" 24 72 0
# Only actual non-meta class_ro_t headers are used as candidate data pointers.
: > "$scratch/ro.candidates"
while read -r ro namevm owner;do
 map "$ro" 72 __objc_const;hexread "$mapped" 72;hexwords "$hex_value"
 (( (words_value[0]&0xe0000001)==0 ))||continue
 printf '%s %s\n' "$ro" "$owner" >> "$scratch/ro.candidates"
done < "$scratch/__objc_const.matches"
scan __objc_data pointers '' "$scratch/ro.candidates" 32 40 1
awk '{print $1, $3}' "$scratch/__objc_data.matches" > "$scratch/class.candidates"
scan __objc_classlist pointers '' "$scratch/class.candidates" 0 8 0
declare -A found_owner=() owner_slot=()
while read -r slot cls owner;do
 [[ -z ${found_owner[$owner]+x} ]]||fail class-ambiguous
 found_owner[$owner]=$cls;owner_slot[$owner]=$slot
done < "$scratch/__objc_classlist.matches"
for owner in ${owners//|/ };do [[ -n ${found_owner[$owner]+x} ]]||gap "class-not-found-$owner";done
(( ${#found_owner[@]}>0 ))||fail class-not-found
scan __objc_methname names "$selectors" '' 0 0 0
declare -A selector_vm_name=() selector_slots=()
while read -r vm selector stringhex;do
 selector_vm_name[$vm]=$selector
 map "$vm" "$((${#selector}+1))" __objc_methname;retain_hex "$mapped" "$((${#selector}+1))" "$stringhex"
 record;printf 'SELECTOR|%s|%s\n' "$selector" "$vm" >> "$receipt"
done < "$scratch/__objc_methname.matches"
if [[ -n ${section_off[__objc_selrefs]+x} ]];then
 scan __objc_selrefs pointers '' "$scratch/__objc_methname.matches" 0 8 0
 while read -r vm namevm selector;do selector_slots[$vm]=$namevm;map "$vm" 8 __objc_selrefs;retain "$mapped" 8;if [[ -n ${chain_off:-} ]];then chain_page "$mapped";fi;record;printf 'SELREF|%s|%s\n' "$vm" "$namevm" >> "$receipt";done < "$scratch/__objc_selrefs.matches"
fi
: > "$scratch/resolved"
declare -A method_seen=()
for owner in ${owners//|/ };do
 [[ -n ${found_owner[$owner]+x} ]]||continue
 cls=${found_owner[$owner]};slot=${owner_slot[$owner]};map "$slot" 8 __objc_classlist;retain "$mapped" 8;if [[ -n ${chain_off:-} ]];then chain_page "$mapped";fi
 readvm "$cls" 40 __objc_data;pointer 0;meta=$value;pointer 8;rawro=$value
 (( (rawro&~0x7fffffffff)==0 ))||fail class-data-flags
 ro=$((rawro&~7));readvm "$ro" 72 __objc_const;pointer 6;namevm=$value
 stringvm "$namevm" 128 __objc_classname;[[ $text_value == "$owner" ]]||fail owner-mismatch
 record;printf 'OWNER|%s|%s|%s\n' "$owner" "$cls" "$slot" >> "$receipt"
 for isclass in 0 1;do
  [[ -n ${owner_kind[$owner|$isclass]+x} ]]||continue
  currentro=$ro
  if ((isclass));then readvm "$meta" 40 __objc_data;pointer 8;rawro=$value;(( (rawro&~0x7fffffffff)==0 ))||fail class-data-flags;currentro=$((rawro&~7));fi
  readvm "$currentro" 72 __objc_const;(( (words_value[0]&0xe0000001)==isclass ))||fail class-ro-flags
  pointer 6;namevm=$value;pointer 8;methodvm=$value
  stringvm "$namevm" 128 __objc_classname;[[ $text_value == "$owner" ]]||fail metaclass-owner-mismatch
  ((methodvm!=0))||{ gap own-method-unavailable;continue; }
  readvm "$methodvm" 8 '__objc_const __objc_methlist';flags=${words_value[0]};count=${words_value[1]};stride=$((flags&65535));small=$(((flags>>31)&1))
  (( (flags&~0x8000ffff)==0&&count<=4096&&((small&&stride==12)||(!small&&stride==24)) ))||fail method-list-encoding
  ((count>0))||continue
  readvm "$((methodvm+8))" "$((count*stride))" '__objc_const __objc_methlist';table=("${words_value[@]}")
  for ((index=0;index<count;index++));do
   entry=$((methodvm+8+index*stride));map "$entry" "$stride" '__objc_const __objc_methlist';words_offset=$mapped;words_value=("${table[@]:index*stride/4:stride/4}")
   if ((small));then
    a=${words_value[0]};b=${words_value[1]};c=${words_value[2]};((a<2147483648))||a=$((a-4294967296));((b<2147483648))||b=$((b-4294967296));((c<2147483648))||c=$((c-4294967296))
    ref=$((entry+a));[[ -n ${selector_slots[$ref]+x} ]]||continue;namevm=${selector_slots[$ref]};types=$((entry+4+b));imp=$((entry+8+c))
   else pointer 0;namevm=$value;pointer 2;types=$value;pointer 4;imp=$value;fi
   [[ -n ${selector_vm_name[$namevm]+x} ]]||continue
   selector=${selector_vm_name[$namevm]}
   [[ -n ${requested[$owner|$selector|$isclass]+x} ]]||continue
   key="$owner|$selector|$isclass";[[ -z ${method_seen[$key]+x} ]]||fail method-ambiguous;method_seen[$key]=1
   stringvm "$types" 128 '__objc_methtype __cstring';abi=$text_value
   map "$imp" 4 __text;((imp%4==0))||fail method-imp-alignment
   printf '%s|%s|%s|%s|%s|%s\n' "$key" "$entry" "$imp" "$mapped" "$abi" "$namevm" >> "$scratch/resolved"
  done
 done
 printf 'owner:%s\t%s\t%s\n' "$owner" "$((SECONDS-started))" "$scan_bytes" >> "$output/progress.tsv"
done
while IFS='|' read -r owner selector isclass;do key="$owner|$selector|$isclass";[[ -n ${method_seen[$key]+x} ]]||gap method-not-found;done < "$scratch/methods"
if [[ -s $scratch/resolved ]];then
 [[ -n ${function_off:-} ]]||fail function-starts-unavailable
 wanted=$(awk -F'|' '{printf "%s%s",sep,$5;sep="|"}' "$scratch/resolved")
 retain_large "$function_off" "$function_size"
 od -An -v -tu4 "$scratch/raw" | awk -v mode=functions -v want="$wanted" -v base="$text_base" -v textend="$((text_base+text_size))" -v total="$function_size" -f "$scratch/scan.awk" > "$scratch/bounds" || fail invalid-function-starts
 record;printf 'SCAN|functionStarts|%s|%s|-|%s\n' "$function_off" "$function_size" "$(wc -l < "$scratch/bounds")" >> "$receipt"
 declare -A ends=();while read -r begin end;do ends[$begin]=$end;done < "$scratch/bounds"
 while IFS='|' read -r owner selector isclass entry imp off abi namevm;do
  [[ -n ${ends[$imp]+x} ]]||{ gap function-boundary-unavailable;continue; }
  length=$((ends[$imp]-imp));if ((length<=0||length>8192||body_bytes+length>65536));then gap function-byte-budget;continue;fi
  map "$imp" "$length" __text;((mapped==off))||fail function-offset
  retain "$off" "$length";body_bytes=$((body_bytes+length))
  record;printf 'METHOD|%s|%s|%s|%s|%s|%s|%s|%s\n' "$owner" "$selector" "$isclass" "$entry" "$imp" "$off" "$length" "$abi" >> "$receipt"
 done < "$scratch/resolved"
fi
[[ $(stat -c '%d:%i:%s:%y:%z' "$binary") == "$before" ]]||fail image-changed
fetch 0 "$header_size";cmp -s "$scratch/header.before" "$scratch/raw"||fail image-header-changed
unset 'retained[0:'"$header_size"']';retain 0 "$header_size"
if ((partial));then fail partial;fi
printf 'STATUS|complete\n' >> "$receipt";terminal=1
