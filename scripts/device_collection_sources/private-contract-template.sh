#!/usr/bin/env bash
# 有界安装技术镜像读取；生成器只追加固定调用，不执行任意用户命令。
set -euo pipefail
set +x
set +v
export LC_ALL=C
CK_READ=0 CK_BODY=0 CK_RANGE_COUNT=0 CK_STARTED=$SECONDS CK_ACTIVE='' CK_ENDED=0
declare -a CK_CRYPTS=() CK_SEGMENTS=() CK_HEADER=()

ck_fail() { printf 'GAP|%s|%s\n' "${1:-reader}" "${2:-failed}"; exit 1; }
ck_exit() { local rc=$?; if [[ -n $CK_ACTIVE ]]; then printf 'APP_END|%s|failed\n' "$CK_ACTIVE"; fi; return "$rc"; }
trap ck_exit EXIT
ck_label() { [[ $1 =~ ^[A-Za-z0-9_.-]{1,96}$ ]] || ck_fail reader invalid-label; }
ck_num() { [[ $1 =~ ^[0-9]{1,16}$ || $1 =~ ^0x[0-9a-fA-F]{1,13}$ ]] || ck_fail reader invalid-number; CK_NUMBER=$(( $1 )); (( CK_NUMBER >= 0 && CK_NUMBER <= 9007199254740991 )) || ck_fail reader number-overflow; }
ck_deadline() { (( SECONDS-CK_STARTED < 180 )) || ck_fail reader deadline; }
ck_charge() {
    local off=$1 len=$2 c co cl
    ck_deadline
    (( off >= 0 && len > 0 && off <= CK_SIZE && len <= CK_SIZE-off )) || ck_fail reader range-bounds
    (( CK_READ+len <= 8388608 )) || ck_fail reader read-budget
    for c in "${CK_CRYPTS[@]}"; do read -r co cl <<< "$c"; (( off >= co+cl || off+len <= co )) || ck_fail reader encrypted-range; done
    CK_READ=$((CK_READ+len))
}
ck_read() {
    local off=$1 len=$2 actual
    ck_charge "$off" "$len"
    CK_B64=$(timeout 20 dd if="$CK_BINARY" iflag=skip_bytes,count_bytes skip="$off" count="$len" status=none | base64 | tr -d '\r\n') || ck_fail reader read-failed
    actual=$(printf '%s' "$CK_B64" | base64 -d | wc -c)
    (( actual == len )) || ck_fail reader short-read
    CK_SHA=$(printf '%s' "$CK_B64" | base64 -d | sha256sum); CK_SHA=${CK_SHA%% *}
}
ck_emit_range() {
    ((CK_RANGE_COUNT<4096)) || ck_fail reader range-count
    printf 'RANGE|%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "$CK_SHA" "$CK_B64"
    CK_RANGE_COUNT=$((CK_RANGE_COUNT+1))
    if declare -F ck_objc_cache >/dev/null; then ck_objc_cache "$1" "$2" "$3"; fi
}
ck_u32() { local o=$1; (( o>=0 && o+4<=${#CK_HEADER[@]} )) || ck_fail header field-bounds; CK_VALUE=$((CK_HEADER[o] + (CK_HEADER[o+1]<<8) + (CK_HEADER[o+2]<<16) + (CK_HEADER[o+3]<<24))); }
ck_begin() { [[ $1 =~ ^[0-9a-f]{64}$ ]] || ck_fail reader recipe-hash; printf 'CK_PRIVATE_BEGIN|1|%s\n' "$1"; }
# Only these bounded installation scalars may be retained before image identity.
# Capture encoded output so embedded NUL/newline bytes cannot disappear in Bash.
ck_identity_field() {
    local metadata=$1 key=$2 expected=$3 raw code value canonical pattern
    case "$key" in
        CFBundleIdentifier) pattern='^[A-Za-z0-9_.-]{1,255}$' ;;
        CFBundleShortVersionString|CFBundleVersion) pattern='^[0-9.]{1,128}$' ;;
        *) ck_fail binding identity-key ;;
    esac
    CK_FIELD_VALUE=''
    if raw=$(timeout 5 plutil -key "$key" "$metadata" 2>/dev/null | head -c 514 | base64 | tr -d '\r\n'); then code=0; else code=$?; fi
    if (( code != 0 )); then
        printf 'IDENTITY_FIELD|%s|queryFailed|%s|-\nGAP|%s|identity-query-failed\n' "$key" "$code" "$key"
        CK_IDENTITY_BAD=1; return
    fi
    value=$(printf '%s' "$raw" | base64 -d 2>/dev/null)
    canonical=$(printf '%s' "$value" | base64 | tr -d '\r\n')
    if [[ $raw != "$canonical" ]]; then canonical=$(printf '%s\n' "$value" | base64 | tr -d '\r\n'); fi
    if [[ $raw != "$canonical" || ! $value =~ $pattern ]]; then
        printf 'IDENTITY_FIELD|%s|invalidScalar|0|-\nGAP|%s|identity-invalid-scalar\n' "$key" "$key"
        CK_IDENTITY_BAD=1; return
    fi
    CK_FIELD_VALUE=$value
    printf 'IDENTITY_FIELD|%s|observed|0|%s\n' "$key" "$value"
    if [[ $value != "$expected" ]]; then
        printf 'GAP|%s|identity-mismatch\n' "$key"; CK_IDENTITY_BAD=1
    fi
}
ck_app() {
    [[ -z $CK_ACTIVE ]] || ck_fail reader unfinished-app
    local id=$1 bundle=$2 version=$3 build=$4 relative=$5 uuid=$6 header_sha=$7 expected_size=$8 mode=$9
    ck_label "$id"; CK_ACTIVE=$id; CK_MODE=$mode; CK_CRYPTS=(); CK_SEGMENTS=(); CK_LAYOUT=0; CK_TABLE_DONE=0; CK_FUNCTION_SHA=''
    printf 'APP_BEGIN|%s\n' "$id"
    [[ $bundle =~ ^[A-Za-z0-9_.-]+$ && $version =~ ^[0-9.]+$ && $build =~ ^[0-9.]+$ ]] || ck_fail binding invalid-identity
    [[ $mode == pinned || $mode == header ]] || ck_fail binding invalid-mode
    local registration app_path app canonical metadata executable identifier actual_version actual_build initial small_size count cursor cmd length i found_uuid='' crypt_offset crypt_length crypt_id
    registration=$(timeout 8 uicache -i "$bundle") || ck_fail binding registration-failed
    app_path=$(printf '%s\n' "$registration" | awk '/^Path: / {sub(/^Path: /, ""); print}')
    [[ $app_path == /*.app && $app_path != *$'\n'* && $app_path != *'/../'* && $app_path != *'/./'* ]] || ck_fail binding registration-path
    app=$(rootfs "$app_path") || ck_fail binding rootfs-failed
    [[ $app == /* && -d $app && ! -L $app ]] || ck_fail binding app-path
    canonical=$(realpath "$app") || ck_fail binding canonical-path
    metadata="$canonical/Info.plist"; CK_METADATA=$metadata
    [[ -f $metadata && ! -L $metadata ]] || ck_fail binding metadata-path
    (( $(stat -c %s "$metadata") <= 1048576 )) || ck_fail binding metadata-budget
    CK_META_STAT=$(stat -c '%d:%i:%s:%y:%z' "$metadata")
    CK_META_BEFORE=$(sha256sum "$metadata")
    CK_IDENTITY_BAD=0
    ck_identity_field "$metadata" CFBundleIdentifier "$bundle"; identifier=$CK_FIELD_VALUE
    ck_identity_field "$metadata" CFBundleShortVersionString "$version"; actual_version=$CK_FIELD_VALUE
    ck_identity_field "$metadata" CFBundleVersion "$build"; actual_build=$CK_FIELD_VALUE
    (( CK_IDENTITY_BAD == 0 )) || ck_fail binding identity-rejected
    executable=$(timeout 5 plutil -key CFBundleExecutable "$metadata" 2>/dev/null) || ck_fail binding executable-query-failed
    [[ $executable =~ ^[A-Za-z0-9_.-]+$ && $executable != . && $executable != .. ]] || ck_fail binding executable-name
    [[ $relative != @main ]] || relative=$executable
    [[ $relative =~ ^[A-Za-z0-9_./-]+$ && $relative != /* && $relative != *'..'* && $relative != *'/./'* ]] || ck_fail binding image-relative-path
    CK_BINARY="$canonical/$relative"
    [[ -f $CK_BINARY && ! -L $CK_BINARY && $(realpath "$CK_BINARY") == "$CK_BINARY" ]] || ck_fail binding image-path
    CK_BEFORE=$(stat -c '%d:%i:%s:%y:%z' "$CK_BINARY")
    CK_SIZE=$(stat -c %s "$CK_BINARY")
    if [[ $mode == pinned ]]; then ck_num "$expected_size"; (( CK_SIZE == CK_NUMBER )) || ck_fail binding size-mismatch; fi
    ck_read 0 32
    read -r -a CK_HEADER <<< "$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | tr '\n' ' ')"
    ck_u32 0; (( CK_VALUE == 4277009103 )) || ck_fail header macho-magic
    ck_u32 4; (( CK_VALUE == 16777228 )) || ck_fail header architecture
    ck_u32 12; if [[ $relative == "$executable" ]]; then ((CK_VALUE==2)) || ck_fail header image-kind; else ((CK_VALUE==6)) || ck_fail header image-kind; fi
    ck_u32 16; count=$CK_VALUE; (( count>0 && count<=2048 )) || ck_fail header command-count
    ck_u32 20; small_size=$((32+CK_VALUE)); (( small_size<=65536 )) || ck_fail header header-budget
    ck_read 0 "$small_size"
    read -r -a CK_HEADER <<< "$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | tr '\n' ' ')"
    cursor=32
    for ((i=0;i<count;i++)); do
        ck_u32 "$cursor"; cmd=$CK_VALUE; ck_u32 "$((cursor+4))"; length=$CK_VALUE
        (( length>=8 && length%8==0 && cursor+length<=small_size )) || ck_fail header load-command-bounds
        if (( cmd==27 )); then
            (( length==24 )) && [[ -z $found_uuid ]] || ck_fail header uuid-command
            printf -v found_uuid '%02x' "${CK_HEADER[@]:cursor+8:16}"
        elif (( cmd==44 || cmd==33 )); then
            (( length>=20 )) || ck_fail header encryption-command
            ck_u32 "$((cursor+8))"; crypt_offset=$CK_VALUE; ck_u32 "$((cursor+12))"; crypt_length=$CK_VALUE; ck_u32 "$((cursor+16))"; crypt_id=$CK_VALUE
            if (( crypt_id != 0 && crypt_length>0 )); then CK_CRYPTS+=("$crypt_offset $crypt_length"); fi
        fi
        cursor=$((cursor+length))
    done
    (( cursor==small_size )) && [[ -n $found_uuid ]] || ck_fail header incomplete-header
    for initial in "${CK_CRYPTS[@]}"; do read -r crypt_offset crypt_length <<< "$initial"; ((crypt_offset>=small_size && crypt_offset+crypt_length<=CK_SIZE)) || ck_fail header encryption-bounds; done
    if [[ $mode == pinned ]]; then [[ $found_uuid == "$uuid" && $CK_SHA == "$header_sha" ]] || ck_fail binding header-identity-mismatch; fi
    printf 'IDENTITY|%s|%s|%s|%s|%s|%s\n' "$bundle" "$version" "$build" "$found_uuid" "$CK_SIZE" "$CK_SHA"
    ck_emit_range header 0 "$small_size"
}
ck_app_end() {
    [[ -n $CK_ACTIVE ]] || ck_fail reader no-app
    [[ $(stat -c '%d:%i:%s:%y:%z' "$CK_BINARY") == "$CK_BEFORE" && $(stat -c '%d:%i:%s:%y:%z' "$CK_METADATA") == "$CK_META_STAT" && $(sha256sum "$CK_METADATA") == "$CK_META_BEFORE" ]] || ck_fail binding changed-during-read
    printf 'APP_END|%s|stable\n' "$CK_ACTIVE"; CK_ACTIVE=''
}
ck_end() { [[ -z $CK_ACTIVE ]] || ck_fail reader unfinished-app; printf 'CK_PRIVATE_END|%s\n' "$CK_READ"; CK_ENDED=1; }
ck_layout() {
    [[ $CK_MODE == pinned ]] || ck_fail layout header-only
    ck_num "$1"; CK_TEXT_VM=$CK_NUMBER; ck_num "$2"; CK_TEXT_FILE=$CK_NUMBER; ck_num "$3"; CK_TEXT_SIZE=$CK_NUMBER; ck_num "$4"; CK_FUNCTION_OFF=$CK_NUMBER; ck_num "$5"; CK_FUNCTION_LEN=$CK_NUMBER
    (( CK_TEXT_FILE+CK_TEXT_SIZE<=CK_SIZE && CK_FUNCTION_OFF+CK_FUNCTION_LEN<=CK_SIZE && CK_FUNCTION_LEN>0 )) || ck_fail layout out-of-bounds
    CK_LAYOUT=1
}
ck_code_section() { ck_num "$1"; CK_CODE_VM=$CK_NUMBER; ck_num "$2"; CK_CODE_SIZE=$CK_NUMBER; }
ck_segment() { local a b c d; ck_num "$1"; a=$CK_NUMBER; ck_num "$2"; b=$CK_NUMBER; ck_num "$3"; c=$CK_NUMBER; ck_num "$4"; d=$CK_NUMBER; (( d<=b && c+d<=CK_SIZE )) || ck_fail segment invalid; CK_SEGMENTS+=("$a $b $c $d"); }
ck_crypt() { local a b; ck_num "$1"; a=$CK_NUMBER; ck_num "$2"; b=$CK_NUMBER; (( a+b<=CK_SIZE )) || ck_fail crypt invalid; CK_CRYPTS+=("$a $b"); }
ck_range() { local off len; ck_label "$1"; [[ $CK_MODE == pinned ]] || ck_fail "$1" header-only; ck_num "$2"; off=$CK_NUMBER; ck_num "$3"; len=$CK_NUMBER; ((len<=8192)) || ck_fail "$1" range-budget; ck_read "$off" "$len"; ck_emit_range "$1" "$off" "$len"; }
ck_check() {
    local off len expected=$3 digest
    ck_num "$1"; off=$CK_NUMBER; ck_num "$2"; len=$CK_NUMBER
    ((len>0&&len<=8192)) && [[ $expected =~ ^[0-9a-f]{64}$ ]] || ck_fail binding metadata-check
    ck_charge "$off" "$len"
    digest=$(timeout 20 dd if="$CK_BINARY" bs=65536 iflag=skip_bytes,count_bytes skip="$off" count="$len" status=none | sha256sum) || ck_fail binding metadata-read
    [[ ${digest%% *} == "$expected" ]] || ck_fail binding metadata-changed
}
ck_functions() {
    (( CK_LAYOUT==1 && CK_TABLE_DONE==0 )) || ck_fail functions layout-or-repeat
    local request=$* item label value wanted='' boundaries table_sha row a b len offset
    for item in $request; do label=${item%%:*}; value=${item#*:}; ck_label "$label"; ck_num "$value"; wanted+=" $label:$CK_NUMBER"; done
    ck_read "$CK_FUNCTION_OFF" "$CK_FUNCTION_LEN"
    table_sha=$CK_SHA
    [[ -z ${CK_FUNCTION_SHA:-} || $table_sha == "$CK_FUNCTION_SHA" ]] || ck_fail functions source-table-changed
    ck_emit_range functionStarts "$CK_FUNCTION_OFF" "$CK_FUNCTION_LEN"
    boundaries=$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | awk -v wanted="$wanted" -v base="$CK_TEXT_VM" -v size="$CK_TEXT_SIZE" -v expected="$CK_FUNCTION_LEN" '
      BEGIN { n=split(wanted,t," "); for(i=1;i<=n;i++) if(t[i]!="") {split(t[i],p,":"); labels[++m]=p[1]; targets[m]=p[2]+0;} address=base; factor=1 }
      { for(j=1;j<=NF;j++) { total++; b=$j+0; if(done) {if(b!=0) bad=1; continue} if(b==0 && factor==1) {done=1;continue} value+=(b%128)*factor; if(value>9007199254740991 || factor>4398046511104) {bad=1;continue} if(b>=128) {factor*=128;continue} nextaddr=address+value; if(nextaddr<=address || nextaddr>=base+size) bad=1; for(k=1;k<=m;k++) if(targets[k]==address && address!=base) {print labels[k] " " address " " nextaddr; found[k]=1;} address=nextaddr;value=0;factor=1; }}
      END { if(total!=expected || bad || !done || factor!=1) exit 2; for(k=1;k<=m;k++) if(!found[k]) print labels[k] " gap gap"; }') || ck_fail functions invalid-function-table
    [[ $table_sha =~ ^[0-9a-f]{64}$ ]] || ck_fail functions table-hash
    CK_TABLE_DONE=1
    while read -r label a b; do
        [[ -n $label ]] || continue
        [[ $label != TABLE_HASH ]] || continue
        if [[ $a == gap ]]; then printf 'GAP|%s|function-start-not-found\n' "$label"; continue; fi
        len=$((b-a)); offset=$((CK_TEXT_FILE+a-CK_TEXT_VM))
        [[ -n ${CK_CODE_VM:-} && -n ${CK_CODE_SIZE:-} ]] || ck_fail functions missing-code-section
        if (( a<CK_CODE_VM || b>CK_CODE_VM+CK_CODE_SIZE || a%4 || b%4 )); then printf 'GAP|%s|function-code-section\n' "$label"; continue; fi
        if (( len>8192 || CK_BODY+len>65536 )); then printf 'GAP|%s|function-body-budget\n' "$label"; continue; fi
        CK_BODY=$((CK_BODY+len))
        ck_read "$offset" "$len"
        printf 'FUNCTION|%s|%s|%s|%s|%s|%s|%s\n' "$label" "$a" "$offset" "$len" "$CK_FUNCTION_OFF" "$CK_FUNCTION_LEN" "$table_sha"
        ck_emit_range "$label.code" "$offset" "$len"
    done <<< "$boundaries"
}
ck_function() { ck_functions "$1:$2"; }
ck_map() {
    local ptr=$1 s vm vmsize off size matches=0
    for s in "${CK_SEGMENTS[@]}"; do read -r vm vmsize off size <<< "$s"; if ((ptr>=vm && ptr-vm<size)); then CK_MAP=$((off+ptr-vm)); CK_AVAILABLE=$((size-(ptr-vm))); matches=$((matches+1)); fi; done
    ((matches==1)) || ck_fail pointer unmapped-pointer
}
ck_string_prefix() {
    local words byte oct escaped='' length=0
    local -a bytes=()
    # ck_read 已限制字节数；先完整消费管道，再截取首个 NUL，避免 SIGPIPE。
    words=$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | tr '\n' ' ') || ck_fail reader string-decode-failed
    read -r -a bytes <<< "$words"
    CK_STRING_LENGTH=0
    for byte in "${bytes[@]}"; do
        printf -v oct '\\%03o' "$byte"; escaped+=$oct; length=$((length+1))
        if ((byte==0)); then CK_STRING_LENGTH=$length; break; fi
    done
    ((CK_STRING_LENGTH>0)) || return 0
    CK_B64=$(printf '%b' "$escaped" | base64 | tr -d '\r\n') || ck_fail reader string-encode-failed
    CK_SHA=$(printf '%b' "$escaped" | sha256sum) || ck_fail reader string-hash-failed
    CK_SHA=${CK_SHA%% *}
}
ck_cstring() {
    local label=$1 offset=$2 available=$3 max
    max=$available; ((max<=256)) || max=256
    ck_read "$offset" "$max"
    ck_string_prefix
    if ((CK_STRING_LENGTH==0)); then printf 'GAP|%s|unterminated-string\n' "$label"; return; fi
    ck_emit_range "$label" "$offset" "$CK_STRING_LENGTH"
}
ck_pointer() {
    local label=$1 slot=$2 ptr bytes
    ck_range "$label.slot" "$slot" 8
    bytes=$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | tr '\n' ' '); read -r -a CK_HEADER <<< "$bytes"
    ck_u32 0; ptr=$CK_VALUE; ck_u32 4; ((CK_VALUE<=2097151)) || ck_fail "$label" non-pointer-or-chained; ptr=$((ptr+(CK_VALUE<<32)))
    ck_map "$ptr"; ck_cstring "$label.string" "$CK_MAP" "$CK_AVAILABLE"
}
ck_indirect() {
    local label=$1 stub=$2 entry=$3 symoff=$4 nsyms=$5 stroff=$6 strsize=$7 index string_index
    ck_range "$label.index" "$entry" 4
    read -r -a CK_HEADER <<< "$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | tr '\n' ' ')"; ck_u32 0; index=$CK_VALUE
    ck_num "$nsyms"; ((index<CK_NUMBER && index<2147483648)) || ck_fail "$label" indirect-index
    ck_num "$symoff"; ck_range "$label.nlist" "$((CK_NUMBER+index*16))" 16
    read -r -a CK_HEADER <<< "$(printf '%s' "$CK_B64" | base64 -d | od -An -v -tu1 | tr '\n' ' ')"; ck_u32 0; string_index=$CK_VALUE
    ck_num "$strsize"; ((string_index<CK_NUMBER)) || ck_fail "$label" string-index; local available=$((CK_NUMBER-string_index))
    ck_num "$stroff"; ck_cstring "$label.string" "$((CK_NUMBER+string_index))" "$available"
}
