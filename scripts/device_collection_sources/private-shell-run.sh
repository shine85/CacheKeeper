#!/bin/sh
# 新文件，无旧版本可备份。一次串行入口；安装身份只取当前登记。
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi
set -euo pipefail
set +x
set +v
export LC_ALL=C
work=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
cd -- "$work"
batch_targets=(@TARGETS@)
target_id='' target_bundle='' target_image='' target_digest=''
select_target() {
    case "$1" in
        # TARGET_CASES
        *) return 1 ;;
    esac
}
result=''
fail() { printf 'failure\t%s\n' "$1" >> "$result/installation.tsv"; exit 1; }
required_tools=(bash cat mktemp mkdir dirname rm od awk dd base64 sha256sum stat timeout tr wc cp cmp realpath uicache rootfs plutil head)
tools_available() {
    local tool
    for tool in "${required_tools[@]}"; do
        command -v "$tool" >/dev/null 2>&1 || fail "missing-tool-$tool"
    done
}
verify() {
    local row name seen='|' expected='|run.sh|'
    local -a names=(run.sh)
    for name in "${batch_targets[@]}"; do names+=("$name.sh"); expected+="$name.sh|"; done
    for name in SHA256SUMS "${names[@]}"; do [[ -f $name && ! -L $name ]] || return 1; done
    while IFS= read -r row || [[ -n $row ]]; do
        [[ $row =~ ^[0-9a-f]{64}\ \ ([a-z.-]+)$ ]] || return 1
        name=${BASH_REMATCH[1]}
        [[ $expected == *"|$name|"* && $seen != *"|$name|"* ]] || return 1
        seen+="$name|"
    done < SHA256SUMS
    for name in "${names[@]}"; do [[ $seen == *"|$name|"* ]] || return 1; done
    sha256sum -c SHA256SUMS
}
field() {
    local key=$1 pattern=$2 encoded value normalized
    if ! encoded=$(timeout 5 plutil -key "$key" "$metadata" 2>/dev/null | head -c 514 | base64 | tr -d '\r\n'); then fail "query-failed-$key"; fi
    value=$(printf '%s' "$encoded" | base64 -d 2>/dev/null)
    normalized=$(printf '%s' "$value" | base64 | tr -d '\r\n')
    if [[ $encoded != "$normalized" ]]; then normalized=$(printf '%s\n' "$value" | base64 | tr -d '\r\n'); fi
    [[ $encoded == "$normalized" && $value =~ $pattern ]] || fail "invalid-scalar-$key"
    FIELD=$value
    printf '%s\t%s\n' "$key" "$value" >> "$result/installation.tsv"
}
run_subject() {
    local registration app_path app canonical metadata metadata_size metadata_stat metadata_sha
    local binary binary_stat FIELD code
    registration=$(timeout 8 uicache -i "$target_bundle" 2>/dev/null) || fail registration-query
    app_path=$(printf '%s\n' "$registration" | awk '/^Path: / {sub(/^Path: /, ""); print}')
    [[ $app_path == /*.app && $app_path != *$'\n'* && $app_path != *'/../'* && $app_path != *'/./'* ]] || fail registration-path
    app=$(rootfs "$app_path") || fail rootfs
    [[ $app == /* && -d $app && ! -L $app ]] || fail app-path
    canonical=$(realpath "$app") || fail app-realpath
    metadata="$canonical/Info.plist"
    [[ -f $metadata && ! -L $metadata ]] || fail metadata-path
    metadata_size=$(stat -c %s "$metadata") || fail metadata-stat
    [[ $metadata_size =~ ^[0-9]+$ ]] && ((metadata_size<=1048576)) || fail metadata-budget
    metadata_stat=$(stat -c '%d:%i:%s:%y:%z' "$metadata") || fail metadata-stat
    metadata_sha=$(sha256sum "$metadata") || fail metadata-hash
    field CFBundleIdentifier '^[A-Za-z0-9_.-]{1,255}$'
    [[ $FIELD == "$target_bundle" ]] || fail bundle-mismatch
    field CFBundleShortVersionString '^[0-9]+(\.[0-9]+)*$'
    field CFBundleVersion '^[0-9]+(\.[0-9]+)*$'
    field CFBundleExecutable '^[A-Za-z0-9_.-]{1,255}$'
    [[ $FIELD != . && $FIELD != .. ]] || fail executable-name
    binary="$canonical/$FIELD"
    if [[ $target_image != PRIMARY ]]; then binary="$canonical/$target_image"; fi
    [[ -f $binary && ! -L $binary && $(realpath "$binary") == "$binary" ]] || fail executable-path
    binary_stat=$(stat -c '%d:%i:%s:%y:%z' "$binary") || fail executable-stat
    printf 'target-id\t%s\nprofile-digest\t%s\nimage\t%s\ninstallation-before\tobserved\n' \
        "$target_id" "$target_digest" "$target_image" >> "$result/installation.tsv"
    printf 'started\n' > "$result/collector-state.txt"
    if "$BASH" "$work/$target_id.sh" "$binary" "$result" "$target_id"; then code=0; else code=$?; fi
    printf '%s\n' "$code" > "$result/collector-exit-code.txt"
    [[ $(stat -c '%d:%i:%s:%y:%z' "$binary") == "$binary_stat" && $(stat -c '%d:%i:%s:%y:%z' "$metadata") == "$metadata_stat" && $(sha256sum "$metadata") == "$metadata_sha" ]] || fail installation-changed
    printf 'installation-after\tstable\n' >> "$result/installation.tsv"
    return "$code"
}

if [[ ${1:-} == --subject ]]; then
    [[ $# == 4 ]] || exit 2
    select_target "$2" || exit 2
    result=$3
    [[ $result == "$work"/result-????????/"$target_id" && -d $result && ! -L $result && $(realpath "$result") == "$result" ]] || exit 2
    [[ $4 =~ ^[0-9]+$ ]] && (($4>=1 && $4<=190)) || exit 2
    trap 'exit 130' INT
    trap 'exit 143' TERM
    : > "$result/installation.tsv"
    tools_available
    verify > "$result/payload-verification.txt" 2>&1 || fail payload-verification
    run_subject
    exit $?
fi
[[ $# == 0 ]] || exit 2
result=$(mktemp -d "$work/result-XXXXXXXX") || exit 2
batch_result=$result
active_pid=''
interrupted=0 interrupt_epoch=0
finish_batch() {
    local code=$?
    trap - EXIT
    printf '%s\n' "$code" > "$batch_result/exit-code.txt"
    printf '技术读取结束，退出码 %s。请交回整个结果目录：%s\n' "$code" "$batch_result"
    if ((code!=0)); then printf '已保留失败和部分证据，无需重复运行。\n'; fi
    return "$code"
}
stop_batch() {
    interrupted=$1
    interrupt_epoch=$((interrupt_epoch+1))
    if [[ -n $active_pid ]]; then kill -"$2" "$active_pid" 2>/dev/null || :; fi
}
wait_supervisor() {
    local wait_epoch
    while :; do
        wait_epoch=$interrupt_epoch
        if wait "$active_pid"; then supervisor_code=0; else supervisor_code=$?; fi
        ((interrupt_epoch!=wait_epoch)) || break
        if ! kill -0 "$active_pid" 2>/dev/null; then
            if wait "$active_pid"; then supervisor_code=0; else supervisor_code=$?; fi
            break
        fi
    done
    active_pid=''
}
trap finish_batch EXIT
trap 'stop_batch 130 INT' INT
trap 'stop_batch 143 TERM' TERM
: > "$result/index.tsv"
: > "$result/installation.tsv"
tools_available
verify > "$result/payload-verification.txt" 2>&1 || fail payload-verification
batch_start=$SECONDS
batch_status=0
for target in "${batch_targets[@]}"; do
    ((interrupted==0)) || exit "$interrupted"
    remaining=$((600-(SECONDS-batch_start)))
    if ((remaining<=2)); then printf 'failure\tbatch-deadline\n' >> "$batch_result/installation.tsv"; batch_status=1; break; fi
    select_target "$target" || exit 1
    result="$batch_result/$target_id"
    mkdir -- "$result" || exit 1
    supervisor_timeout_seconds=190
    ((remaining>=192)) || supervisor_timeout_seconds=$((remaining-2))
    printf '开始 %s；包含安装预检最多 %s 秒。\n' "$target_id" "$supervisor_timeout_seconds"
    timeout -k 2 "$supervisor_timeout_seconds" "$BASH" "$work/run.sh" --subject "$target_id" "$result" "$supervisor_timeout_seconds" \
        > "$result/stdout.txt" 2> "$result/stderr.txt" &
    active_pid=$!
    # 重复信号会打断 wait；真正回收监督器后才能发布目标终态和 index。
    wait_supervisor
    code=$supervisor_code
    printf '%s\n' "$code" > "$result/exit-code.txt"
    printf '%s\t%s\t%s\n' "$target_id" "$target_digest" "$code" >> "$batch_result/index.tsv"
    printf '结束 %s，退出码 %s。\n' "$target_id" "$code"
    ((interrupted==0)) || exit "$interrupted"
    if ((code!=0)); then batch_status=1; fi
done
exit "$batch_status"
