# 仅追加到已 pin 的 reader；沿用 ck_read 的预算、加密与实际长度检查。
declare -a CK_OBJC_KNOWN_RO=()
CK_OBJC_STUB_VM=0 CK_OBJC_STUB_SIZE=0 CK_OBJC_SELREF_VM=0 CK_OBJC_SELREF_SIZE=0
CK_OBJC_RO_VM=0 CK_OBJC_RO_SIZE=0
ck_objc_stub_region() { ck_num "$1"; CK_OBJC_STUB_VM=$CK_NUMBER; ck_num "$2"; CK_OBJC_STUB_SIZE=$CK_NUMBER; }
ck_objc_selref_region() { ck_num "$1"; CK_OBJC_SELREF_VM=$CK_NUMBER; ck_num "$2"; CK_OBJC_SELREF_SIZE=$CK_NUMBER; }
ck_objc_ro_region() {
    ck_num "$1"; CK_OBJC_RO_VM=$CK_NUMBER; ck_num "$2"; CK_OBJC_RO_SIZE=$CK_NUMBER
    ((CK_OBJC_RO_VM%8==0 && CK_OBJC_RO_SIZE>=72 && CK_OBJC_RO_VM+CK_OBJC_RO_SIZE<=9007199254740991)) || ck_fail ro-region invalid-region
}
ck_known_ro() {
    ck_num "$1"; local vm=$CK_NUMBER
    [[ $2 =~ ^[A-Za-z_][A-Za-z0-9_]{0,95}$ && $3 =~ ^[0-9a-f]{64}$ ]] && ((vm%8==0)) || ck_fail known-ro invalid-pin
    CK_OBJC_KNOWN_RO+=("$vm $2 $3")
}
ck_objc_words() { read -r -a CK_HEADER <<< "$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | tr '\n' ' ')"; }
ck_objc_pointer_at() {
    local at=$1 low high
    ck_u32 "$at"; low=$CK_VALUE; ck_u32 "$((at+4))"; high=$CK_VALUE
    ((high<=2097151)) || return 1
    CK_OBJC_POINTER=$((low+(high<<32)))
}
ck_objc_emit_bytes() {
    local label=$1 offset=$2 count=$3 escaped=$4
    CK_B64=$(printf '%b' "$escaped" | base64 | tr -d '\r\n')
    CK_SHA=$(printf '%b' "$escaped" | sha256sum); CK_SHA=${CK_SHA%% *}
    ck_emit_range "$label" "$offset" "$count"
}
ck_objc_stub() {
    local label=$1 pc max=${3:-32} begin used=0 stage=0 word imm page=0 slot=0 target=0 item oct bytes='' fileoff firstoff=0
    CK_OBJC_OBS_SELECTOR='' CK_OBJC_OBS_SELECTOR_VM=0
    ck_label "$label"; [[ $CK_MODE == pinned ]] || ck_fail "$label" header-only
    ck_num "$2"; pc=$CK_NUMBER; begin=$pc; ck_num "$max"; max=$CK_NUMBER
    ((max>=12 && max<=32 && max%4==0)) || ck_fail "$label" stub-budget
    if ((pc%4!=0 || pc<CK_OBJC_STUB_VM || pc+4>CK_OBJC_STUB_VM+CK_OBJC_STUB_SIZE)); then printf 'GAP|%s|outside-objc-stubs\n' "$label"; return; fi
    while ((used<max)); do
        if ((pc+4>CK_OBJC_STUB_VM+CK_OBJC_STUB_SIZE)); then
            ((used==0)) || ck_objc_emit_bytes "$label.code" "$firstoff" "$used" "$bytes"
            printf 'GAP|%s|incomplete-stub\n' "$label"; return
        fi
        ck_map "$pc"; fileoff=$CK_MAP; ((used!=0)) || firstoff=$fileoff
        ((fileoff==firstoff+used)) || ck_fail "$label" noncontiguous-stub
        ((CK_AVAILABLE>=4)) || ck_fail "$label" stub-range-bounds
        ck_read "$fileoff" 4; ck_objc_words; ck_u32 0; word=$CK_VALUE
        for item in "${CK_HEADER[@]}"; do printf -v oct '\\%03o' "$item"; bytes+=$oct; done
        used=$((used+4))
        if ((stage==0 && (word==0xd503201f || word==0xd503245f || word==0xd503249f || word==0xd50324df))); then
            : # Only entry NOP/BTI hints are accepted.
        elif ((stage==0 && (word&0x9f00001f)==0x90000001)); then
            imm=$((((word>>5)&0x7ffff)<<2 | ((word>>29)&3)))
            ((imm<1048576)) || imm=$((imm-2097152))
            page=$(((pc&~4095)+(imm<<12))); stage=1
        elif ((stage==1 && (word&0xffc003ff)==0xf9400021)); then
            slot=$((page+((word>>10)&0xfff)*8)); stage=2
        elif ((stage==2 && (word&0xfc000000)==0x14000000)); then
            imm=$((word&0x3ffffff)); ((imm<33554432)) || imm=$((imm-67108864))
            target=$((pc+imm*4))
            ck_objc_emit_bytes "$label.code" "$firstoff" "$used" "$bytes"
            if ((slot%8!=0 || slot<CK_OBJC_SELREF_VM || slot+8>CK_OBJC_SELREF_VM+CK_OBJC_SELREF_SIZE)); then printf 'GAP|%s|selector-slot-outside-section\n' "$label"; return; fi
            ck_map "$slot"; ((CK_AVAILABLE>=8)) || ck_fail "$label" selector-slot-bounds
            ck_range "$label.slot" "$CK_MAP" 8; ck_objc_words
            if ! ck_objc_pointer_at 0; then printf 'GAP|%s|unsupported-selector-pointer\n' "$label"; return; fi
            CK_OBJC_OBS_SELECTOR_VM=$CK_OBJC_POINTER
            ck_map "$CK_OBJC_POINTER"; ck_cstring "$label.string" "$CK_MAP" "$CK_AVAILABLE"
            CK_OBJC_OBS_SELECTOR=$(printf '%s' "$CK_B64" | base64 -d | tr -d '\000')
            [[ $CK_OBJC_OBS_SELECTOR =~ ^[A-Za-z_][A-Za-z0-9_:]*$ ]] || CK_OBJC_OBS_SELECTOR=''
            return
        else
            ck_objc_emit_bytes "$label.code" "$firstoff" "$used" "$bytes"
            printf 'GAP|%s|unsupported-stub-instruction\n' "$label"; return
        fi
        pc=$((pc+4))
    done
    ck_objc_emit_bytes "$label.code" "$firstoff" "$used" "$bytes"
    printf 'GAP|%s|incomplete-stub\n' "$label"
}
ck_objc_classref() {
    local label=$1 slot=$2 classvm rawdata row ro pinned_ro name='' expected='' matches=0 namevm maximum actual_len actual_name
    CK_OBJC_OBS_CLASS='' CK_OBJC_OBS_OWNER=''
    ck_label "$label"; [[ $CK_MODE == pinned ]] || ck_fail "$label" header-only
    ck_range "$label.slot" "$slot" 8; ck_objc_words
    if ! ck_objc_pointer_at 0; then printf 'GAP|%s|unsupported-class-pointer\n' "$label"; return; fi
    classvm=$CK_OBJC_POINTER
    ((classvm%8==0)) || { printf 'GAP|%s|unsupported-class-pointer\n' "$label"; return; }
    ck_map "$classvm"; ((CK_AVAILABLE>=40)) || ck_fail "$label" class-range-bounds
    ck_range "$label.class" "$CK_MAP" 40; ck_objc_words
    if ! ck_objc_pointer_at 32; then printf 'GAP|%s|unsupported-class-data\n' "$label"; return; fi
    rawdata=$CK_OBJC_POINTER
    ro=$((rawdata&~7))
    for row in "${CK_OBJC_KNOWN_RO[@]}"; do
        read -r pinned_ro name expected <<< "$row"
        if ((ro==pinned_ro)); then
            matches=$((matches+1)); CK_OBJC_MATCH_NAME=$name CK_OBJC_MATCH_SHA=$expected
        fi
    done
    if ((matches>1 || (matches==0 && CK_OBJC_RO_SIZE==0))); then printf 'GAP|%s|unsupported-class-data\n' "$label"; return; fi
    if ((CK_OBJC_RO_SIZE>0 && (ro<CK_OBJC_RO_VM || ro+72>CK_OBJC_RO_VM+CK_OBJC_RO_SIZE))); then
        printf 'GAP|%s|class-ro-outside-section\n' "$label"; return
    fi
    if ((matches==1)); then name=$CK_OBJC_MATCH_NAME; expected=$CK_OBJC_MATCH_SHA; else name=''; expected=''; fi
    ck_map "$ro"; ((CK_AVAILABLE>=72)) || ck_fail "$label" ro-range-bounds
    ck_range "$label.ro" "$CK_MAP" 72
    if [[ -n $expected && $CK_SHA != "$expected" ]]; then printf 'GAP|%s|pinned-ro-mismatch\n' "$label"; return; fi
    ck_objc_words
    if ! ck_objc_pointer_at 24; then printf 'GAP|%s|unsupported-class-name-pointer\n' "$label"; return; fi
    namevm=$CK_OBJC_POINTER; ck_map "$namevm"; maximum=$CK_AVAILABLE; ((maximum<=128)) || maximum=128
    # Keep the observed name byte-exact; known names additionally retain their pin.
    ck_read "$CK_MAP" "$maximum"
    actual_len=$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | awk '{for(i=1;i<=NF;i++){n++;if($i==0){print n;exit}}}')
    if [[ -z $actual_len ]]; then printf 'GAP|%s|unterminated-class-name\n' "$label"; return; fi
    ((actual_len>1)) || { printf 'GAP|%s|empty-class-name\n' "$label"; return; }
    actual_name=$(printf '%s' "$CK_B64" | base64 -d | head -c "$((actual_len-1))")
    if [[ -n $name ]] && { ((actual_len!=${#name}+1)) || [[ $actual_name != "$name" ]]; }; then printf 'GAP|%s|pinned-class-name-mismatch\n' "$label"; return; fi
    CK_B64=$(printf '%s' "$CK_B64" | base64 -d | head -c "$actual_len" | base64 | tr -d '\r\n')
    CK_SHA=$(printf '%s' "$CK_B64" | base64 -d | sha256sum); CK_SHA=${CK_SHA%% *}
    ck_emit_range "$label.name" "$CK_MAP" "$actual_len"
    if [[ $actual_name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then CK_OBJC_OBS_OWNER=$actual_name; fi
    if ((matches==1)); then CK_OBJC_OBS_CLASS=$CK_OBJC_OBS_OWNER; fi
}

# Saved ranges form the only metadata cache. Reuse them across the three queries.
declare -a CK_OBJC_CACHE_OFF=() CK_OBJC_CACHE_LEN=() CK_OBJC_CACHE_WORDS=()
CK_OBJC_REQUESTS=''
ck_objc_cache() {
    [[ $1 != header && $1 != functionStarts && $1 != *.code ]] || return 0
    CK_OBJC_CACHE_OFF+=("$2"); CK_OBJC_CACHE_LEN+=("$3")
    CK_OBJC_CACHE_WORDS+=("$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | tr '\n' ' ')")
}
ck_objc_cached() {
    local off=$1 i start length
    CK_OBJC_CACHE_INDEX=-1 CK_OBJC_NEXT=$CK_SIZE
    for ((i=0;i<${#CK_OBJC_CACHE_OFF[@]};i++)); do
        start=${CK_OBJC_CACHE_OFF[i]}; length=${CK_OBJC_CACHE_LEN[i]}
        if ((start<=off && off<start+length)); then CK_OBJC_CACHE_INDEX=$i; return; fi
        if ((start>off && start<CK_OBJC_NEXT)); then CK_OBJC_NEXT=$start; fi
    done
}
ck_objc_fetch() {
    local off=$1 length=$2 cursor=$1 end=$(( $1+$2 )) index start take count
    local -a result=() cached=()
    while ((cursor<end)); do
        ck_objc_cached "$cursor"; index=$CK_OBJC_CACHE_INDEX
        if ((index<0)); then
            take=$((end-cursor)); ((take<=8192)) || take=8192
            ((cursor+take<=CK_OBJC_NEXT)) || take=$((CK_OBJC_NEXT-cursor))
            ((CK_OBJC_META_NUMBER<4096)) || ck_fail "$CK_OBJC_LABEL" metadata-count
            ck_read "$cursor" "$take"
            ck_emit_range "$CK_OBJC_LABEL.meta$CK_OBJC_META_NUMBER" "$cursor" "$take"
            CK_OBJC_META_NUMBER=$((CK_OBJC_META_NUMBER+1)); index=$((${#CK_OBJC_CACHE_OFF[@]}-1))
        fi
        start=${CK_OBJC_CACHE_OFF[index]}; count=${CK_OBJC_CACHE_LEN[index]}
        take=$((count-(cursor-start))); ((cursor+take<=end)) || take=$((end-cursor))
        read -r -a cached <<< "${CK_OBJC_CACHE_WORDS[index]}"
        result+=("${cached[@]:cursor-start:take}"); cursor=$((cursor+take))
    done
    CK_HEADER=("${result[@]}")
}
ck_objc_fetch_vm() {
    ck_map "$1"; ((CK_AVAILABLE >= $2)) || ck_fail "$CK_OBJC_LABEL" metadata-bounds
    ck_objc_fetch "$CK_MAP" "$2"
}
ck_objc_string_fetch() {
    local vm=$1 maximum=$2 off cursor i byte index count start take escaped='' oct
    ck_map "$vm"; off=$CK_MAP; ((maximum<=CK_AVAILABLE)) || maximum=$CK_AVAILABLE
    cursor=$off; CK_OBJC_STRING=''
    while ((cursor<off+maximum)); do
        ck_objc_cached "$cursor"; index=$CK_OBJC_CACHE_INDEX
        if ((index<0)); then
            take=$((off+maximum-cursor)); ((cursor+take<=CK_OBJC_NEXT)) || take=$((CK_OBJC_NEXT-cursor))
            ((CK_OBJC_META_NUMBER<4096)) || ck_fail "$CK_OBJC_LABEL" metadata-count
            ck_read "$cursor" "$take"; ck_objc_words; count=0; escaped=''
            for byte in "${CK_HEADER[@]}"; do
                printf -v oct '\\%03o' "$byte"; escaped+=$oct; count=$((count+1))
                ((byte!=0)) || break
            done
            ck_objc_emit_bytes "$CK_OBJC_LABEL.meta$CK_OBJC_META_NUMBER" "$cursor" "$count" "$escaped"
            CK_OBJC_META_NUMBER=$((CK_OBJC_META_NUMBER+1)); index=$((${#CK_OBJC_CACHE_OFF[@]}-1))
        fi
        read -r -a CK_HEADER <<< "${CK_OBJC_CACHE_WORDS[index]}"; start=${CK_OBJC_CACHE_OFF[index]}
        for ((i=cursor-start;i<${#CK_HEADER[@]} && cursor<off+maximum;i++)); do
            byte=${CK_HEADER[i]}; cursor=$((cursor+1))
            if ((byte==0)); then return 0; fi
            ((byte>=32 && byte<127)) || return 1
            printf -v oct '\\%03o' "$byte"; printf -v oct '%b' "$oct"; CK_OBJC_STRING+=$oct
        done
    done
    return 1
}
ck_objc_follow() {
    local label=$1 classoff=$2 owner=$3 selector_vm=$4 selector=$5 class_method=$6
    local classvm metaclass ro rawdata name methods flags count stride small entries index entry namevm types imp found=0 foundimp=0 foundtypes=0 a b c
    CK_OBJC_LABEL=$label CK_OBJC_META_NUMBER=0
    ck_objc_fetch "$classoff" 8; ck_objc_pointer_at 0 || ck_fail "$label" class-pointer
    classvm=$CK_OBJC_POINTER; ((classvm%8==0)) || ck_fail "$label" class-alignment
    ck_objc_fetch_vm "$classvm" 40; ck_objc_pointer_at 0 || ck_fail "$label" metaclass-pointer; metaclass=$CK_OBJC_POINTER
    ck_objc_pointer_at 32 || ck_fail "$label" class-data; rawdata=$CK_OBJC_POINTER
    (( (rawdata & ~0x7fffffffff)==0 )) || { printf 'GAP|%s|class-data-flags\n' "$label"; return; }
    ro=$((rawdata&0x7ffffffff8)); ck_objc_fetch_vm "$ro" 72
    ck_u32 0; flags=$CK_VALUE; (( (flags&0xe0000001)==0 )) || { printf 'GAP|%s|class-ro-flags\n' "$label"; return; }
    ck_objc_pointer_at 32 || ck_fail "$label" method-pointer; methods=$CK_OBJC_POINTER
    ck_objc_pointer_at 24 || ck_fail "$label" class-name; name=$CK_OBJC_POINTER
    if ! ck_objc_string_fetch "$name" 128 || [[ $CK_OBJC_STRING != "$owner" ]]; then printf 'GAP|%s|owner-mismatch\n' "$label"; return; fi
    if ((class_method)); then
        ((metaclass%8==0)) || ck_fail "$label" metaclass-alignment
        ck_objc_fetch_vm "$metaclass" 40; ck_objc_pointer_at 32 || ck_fail "$label" metaclass-data; rawdata=$CK_OBJC_POINTER
        (( (rawdata & ~0x7fffffffff)==0 )) || { printf 'GAP|%s|class-data-flags\n' "$label"; return; }
        ro=$((rawdata&0x7ffffffff8)); ck_objc_fetch_vm "$ro" 72
        ck_u32 0; flags=$CK_VALUE; (( (flags&0xe0000001)==1 )) || { printf 'GAP|%s|metaclass-ro-flags\n' "$label"; return; }
        ck_objc_pointer_at 32 || ck_fail "$label" method-pointer; methods=$CK_OBJC_POINTER
        ck_objc_pointer_at 24 || ck_fail "$label" metaclass-name; name=$CK_OBJC_POINTER
        if ! ck_objc_string_fetch "$name" 128 || [[ $CK_OBJC_STRING != "$owner" ]]; then printf 'GAP|%s|metaclass-mismatch\n' "$label"; return; fi
    fi
    if ! ck_objc_string_fetch "$selector_vm" 256 || [[ $CK_OBJC_STRING != "$selector" ]]; then printf 'GAP|%s|selector-pin-mismatch\n' "$label"; return; fi
    if ((methods==0 || methods%4)); then printf 'GAP|%s|own-method-unavailable\n' "$label"; return; fi
    ck_objc_fetch_vm "$methods" 8; ck_u32 0; flags=$CK_VALUE; ck_u32 4; count=$CK_VALUE
    small=$(( (flags>>31)&1 )); stride=$((flags&65535))
    if (( (flags&~0x8000ffff)!=0 || count>4096 || (small && stride!=12) || (!small && (stride!=24 || methods%8)) )); then printf 'GAP|%s|method-list-encoding\n' "$label"; return; fi
    if ((count==0)); then printf 'GAP|%s|own-method-unavailable\n' "$label"; return; fi
    ck_objc_fetch_vm "$((methods+8))" "$((count*stride))"
    local -a table=("${CK_HEADER[@]}")
    for ((index=0;index<count;index++)); do
        ck_deadline; CK_HEADER=("${table[@]:index*stride:stride}"); entry=$((methods+8+index*stride))
        if ((small)); then
            ck_u32 0; a=$CK_VALUE; ((a<2147483648)) || a=$((a-4294967296))
            ck_u32 4; b=$CK_VALUE; ((b<2147483648)) || b=$((b-4294967296))
            ck_u32 8; c=$CK_VALUE; ((c<2147483648)) || c=$((c-4294967296))
            (( (entry+a)%8==0 )) || { printf 'GAP|%s|selector-reference-alignment\n' "$label"; return; }
            ck_objc_fetch_vm "$((entry+a))" 8; ck_objc_pointer_at 0 || ck_fail "$label" selector-pointer
            namevm=$CK_OBJC_POINTER; types=$((entry+4+b)); ((b!=0)) || types=0; imp=$((entry+8+c))
        else
            ck_objc_pointer_at 0 || ck_fail "$label" selector-pointer; namevm=$CK_OBJC_POINTER
            ck_objc_pointer_at 8 || ck_fail "$label" types-pointer; types=$CK_OBJC_POINTER
            ck_objc_pointer_at 16 || ck_fail "$label" imp-pointer; imp=$CK_OBJC_POINTER
        fi
        ((namevm==selector_vm)) || continue
        found=$((found+1)); if ((found>1 || types==0)); then printf 'GAP|%s|ambiguous-or-untyped-method\n' "$label"; return; fi
        foundtypes=$types; foundimp=$imp
        if ! ck_objc_string_fetch "$types" 128; then printf 'GAP|%s|invalid-method-types\n' "$label"; return; fi
        if ((imp%4 || imp<CK_CODE_VM || imp>=CK_CODE_VM+CK_CODE_SIZE)); then printf 'GAP|%s|implementation-outside-text\n' "$label"; return; fi
    done
    if ((found!=1)); then printf 'GAP|%s|pinned-selector-not-matched\n' "$label"; return; fi
    CK_OBJC_REQUESTS+=" $label:$foundimp"
}
