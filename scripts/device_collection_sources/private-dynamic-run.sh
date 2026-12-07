#!/bin/sh
# 独立包一次入口；只读当前京东安装镜像，版本仅作报告身份。
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi
set -euo pipefail
set +x
set +v
export LC_ALL=C
work=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
cd -- "$work"
batch_mode=false
sealed_self_check_only=false
if [[ $sealed_self_check_only == true && $# != 0 ]]; then exit 2; fi
batch_targets=()
target_id=jd-r4
target_bundle=com.360buy.jdmobile
target_image=PRIMARY
target_digest=''
sealed_reader_sha=''
select_target() {
    case "$1" in
        # SEALED_TARGET_CASES
        *) return 1 ;;
    esac
}
result=''
reader_started=false
reader_command_status=''
reader_status_source=timeout-command
supervisor_timeout_seconds=190
supervisor_kill_grace_seconds=2
write_execution() {
    local code=$1 source=$reader_status_source status=null
    if [[ $reader_command_status =~ ^[0-9]+$ ]]; then status=$reader_command_status
    elif [[ $reader_started == true ]]; then source=not-recorded
    else source=not-started; fi
    printf '{"schemaVersion":1,"readerStarted":%s,"readerCommandStatus":%s,"readerCommandStatusSource":"%s","supervisor":{"deadlineConfiguredSeconds":%s,"killGraceConfiguredSeconds":%s},"finalExitCode":%s}\n' \
        "$reader_started" "$status" "$source" "$supervisor_timeout_seconds" \
        "$supervisor_kill_grace_seconds" "$code" > "$result/execution.json"
}
finish() {
    local code=$?
    trap - EXIT
    printf '%s\n' "$code" > "$result/exit-code.txt" || return 2
    write_execution "$code" || return 2
    printf '技术读取结束，退出码 %s。请将整个结果目录交回：%s\n' "$code" "$result"
    if ((code!=0)); then printf '本轮保留了明确失败及已读证据，无需重复运行或手工查找接口。\n'; fi
    return "$code"
}
fail() { printf 'failure\t%s\n' "$1" >> "$result/installation.tsv"; exit 1; }
verify() {
    local row name seen='|'
    for name in SHA256SUMS run.sh ck-private-reader; do
        [[ -f $name && ! -L $name ]] || return 1
    done
    while IFS= read -r row || [[ -n "$row" ]]; do
        [[ $row =~ ^[0-9a-f]{64}\ \ (run\.sh|ck-private-reader)$ ]] || return 1
        name=${BASH_REMATCH[1]}
        [[ $seen != *"|$name|"* ]] || return 1
        seen+="$name|"
        if [[ $name == ck-private-reader ]]; then sealed_reader_sha=${row%% *}; fi
    done < SHA256SUMS
    [[ $seen == *'|run.sh|'* && $seen == *'|ck-private-reader|'* ]] || return 1
    sha256sum -c SHA256SUMS
}
record_reader_integrity() {
    local phase=$1 digest mode
    if [[ -f $work/ck-private-reader && ! -L $work/ck-private-reader ]]; then
        digest=$(sha256sum "$work/ck-private-reader" | awk '{print $1}') || digest=unavailable
        mode=$(stat -c '%a:%s' "$work/ck-private-reader") || mode=unavailable
    else
        digest=unavailable
        mode=unavailable
    fi
    printf '%s\t%s\t%s\n' "$phase" "$digest" "$mode" >> "$result/reader-integrity.tsv"
}
verify_with_evidence() {
    local output=$1
    record_reader_integrity before-verification
    if verify > "$output" 2>&1; then
        record_reader_integrity after-verification
        return 0
    else
        local code=$?
        record_reader_integrity after-verification-failure
        return "$code"
    fi
}
prepare_execution_copy() {
    local directory=$1 original copied
    execution_reader="$directory/reader-execution"
    [[ ! -e $execution_reader && ! -L $execution_reader ]] || fail execution-copy-exists
    cp -- "$work/ck-private-reader" "$execution_reader" || fail execution-copy
    original=$(sha256sum "$work/ck-private-reader" | awk '{print $1}') || fail execution-copy-hash
    copied=$(sha256sum "$execution_reader" | awk '{print $1}') || fail execution-copy-hash
    [[ $sealed_reader_sha =~ ^[0-9a-f]{64}$ && $original == "$sealed_reader_sha" && $copied == "$sealed_reader_sha" ]] || fail execution-copy-mismatch
    chmod u+x "$execution_reader" || fail reader-executable
    printf 'before-execution\t%s\n' "$copied" > "$directory/execution-integrity.tsv"
}
record_execution_copy() {
    local directory=$1 digest
    digest=$(sha256sum "$execution_reader" | awk '{print $1}') || digest=unavailable
    printf 'after-execution\t%s\n' "$digest" >> "$directory/execution-integrity.tsv"
}
reader_self_check() {
    local startup="$result/startup" code marker
    mkdir -- "$startup" || fail reader-self-check-directory
    prepare_execution_copy "$startup"
    printf '先检查工具自身能否启动；此阶段不查询 APP。\n'
    timeout -k 2 10 "$execution_reader" --self-check > "$startup/stdout.txt" 2> "$startup/stderr.txt" &
    active_pid=$!
    wait_supervisor
    code=$supervisor_code
    printf '%s\n' "$code" > "$startup/exit-code.txt"
    record_execution_copy "$startup"
    ((interrupted==0)) || exit "$interrupted"
    ((code==0)) || fail reader-self-check
    marker=$(base64 < "$startup/stdout.txt" | tr -d '\r\n') || fail reader-self-check-output
    [[ $marker == Q0tfUFJJVkFURV9SRUFERVJfU0VMRl9DSEVDS19WMQo= && ! -s $startup/stderr.txt ]] || fail reader-self-check-output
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
registration=$(timeout 8 uicache -i "$target_bundle" 2>/dev/null) || fail registration-query
app_path=$(printf '%s\n' "$registration" | awk '/^Path: / {sub(/^Path: /, ""); print}')
[[ $app_path == /*.app && $app_path != *$'\n'* && $app_path != *'/../'* && $app_path != *'/./'* ]] || fail registration-path
app=$(rootfs "$app_path") || fail rootfs
[[ $app == /* && -d $app && ! -L $app ]] || fail app-path
canonical=$(realpath "$app") || fail app-realpath
metadata="$canonical/Info.plist"
[[ -f $metadata && ! -L $metadata ]] || fail metadata-path
metadata_size=$(stat -c %s "$metadata") || fail metadata-stat
[[ $metadata_size =~ ^[0-9]+$ ]] && (( metadata_size<=1048576 )) || fail metadata-budget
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
if [[ $batch_mode == true ]]; then
    printf 'target-id\t%s\nprofile-digest\t%s\nimage\t%s\n' "$target_id" "$target_digest" "$target_image" >> "$result/installation.tsv"
fi
printf 'installation-before\tobserved\n' >> "$result/installation.tsv"
image_system=$(jbroot "$binary") || fail image-system-path
result_system=$(jbroot "$result") || fail result-system-path
[[ $image_system == /* && $image_system != *$'\n'* && $result_system == /* && $result_system != *$'\n'* ]] || fail system-path
image_back=$(rootfs "$image_system") || fail image-roundtrip
result_back=$(rootfs "$result_system") || fail result-roundtrip
[[ $(realpath "$image_back") == "$binary" && $(realpath "$result_back") == "$result" ]] || fail system-path-roundtrip
[[ $(stat -L -c '%d:%i' "$image_back") == $(stat -L -c '%d:%i' "$binary") && $(stat -L -c '%d:%i' "$result_back") == $(stat -L -c '%d:%i' "$result") ]] || fail system-path-identity
printf '正在自动定位 %s 的缓存类与指定方法；不必打开 APP。\n' "$target_id"
prepare_execution_copy "$result"
record_reader_integrity after-chmod
reader_started=true
write_execution 1 || exit 2
if [[ $batch_mode == true ]]; then
    if "$execution_reader" "$image_system" "$result_system/receipt.bin" \
        "$result_system/progress.json" "$target_id" > "$result/reader-stdout.txt" 2> "$result/stderr.txt"; then code=0; else code=$?; fi
elif timeout -k "$supervisor_kill_grace_seconds" "$supervisor_timeout_seconds" \
    "$execution_reader" "$image_system" "$result_system/receipt.bin" \
    "$result_system/progress.json" > "$result/reader-stdout.txt" 2> "$result/stderr.txt"; then
    code=0
else
    code=$?
fi
reader_command_status=$code
record_execution_copy "$result"
record_reader_integrity after-reader-command
printf '%s\n' "$code" > "$result/reader-exit-code.txt"
[[ $(stat -c '%d:%i:%s:%y:%z' "$binary") == "$binary_stat" && $(stat -c '%d:%i:%s:%y:%z' "$metadata") == "$metadata_stat" && $(sha256sum "$metadata") == "$metadata_sha" ]] || fail installation-changed
printf 'installation-after\tstable\n' >> "$result/installation.tsv"
exit "$code"
}

if [[ ${1:-} == --subject ]]; then
    [[ $batch_mode == true && $# == 4 ]] || exit 2
    select_target "$2" || exit 2
    result=$3
    [[ $result == "$work"/result-????????/"$target_id" && -d $result && ! -L $result && $(realpath "$result") == "$result" ]] || exit 2
    [[ $4 =~ ^[0-9]+$ ]] && (( $4>=1 && $4<=190 )) || exit 2
    supervisor_timeout_seconds=$4
    reader_status_source=reader-command
    trap finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    : > "$result/stderr.txt"
    : > "$result/installation.tsv"
    if ! verify_with_evidence "$result/payload-verification.txt"; then fail payload-verification; fi
    run_subject
    exit 2
fi
self_check_only=$sealed_self_check_only
if [[ $# == 1 && $1 == --self-check-only && $batch_mode == true ]]; then
    self_check_only=true
elif [[ $# != 0 ]]; then
    exit 2
fi
result=$(mktemp -d "$work/result-XXXXXXXX") || exit 2
if [[ $batch_mode == false ]]; then
    trap finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
else
    batch_result=$result
    active_pid=''
    interrupted=0
    interrupt_epoch=0
    finish_batch() {
        local code=$?
        trap - EXIT
        printf '%s\n' "$code" > "$batch_result/exit-code.txt"
        printf '集中技术读取结束，退出码 %s。请交回整个结果目录：%s\n' "$code" "$batch_result"
        return "$code"
    }
    stop_batch() {
        interrupted=$1
        interrupt_epoch=$((interrupt_epoch+1))
        if [[ -n $active_pid ]]; then kill -"$2" "$active_pid" 2>/dev/null || :; fi
    }
    trap finish_batch EXIT
    trap 'stop_batch 130 INT' INT
    trap 'stop_batch 143 TERM' TERM
    : > "$result/index.tsv"
fi
: > "$result/stderr.txt"
if [[ $self_check_only == true ]]; then printf 'self-check-only-v1\n' > "$result/mode.txt"; fi
if ! verify_with_evidence "$result/payload-verification.txt"; then fail payload-verification; fi
required_tools=(timeout stat base64 tr awk sha256sum chmod cp)
if [[ $self_check_only == false ]]; then required_tools+=(uicache rootfs jbroot realpath plutil head); fi
for tool in "${required_tools[@]}"; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing-tool-$tool"
done
if [[ $batch_mode == false ]]; then : > "$result/installation.tsv"; run_subject; exit 2; fi
reader_self_check
if [[ $self_check_only == true ]]; then
    printf '读取器启动自检已通过；本次未查询或读取任何 APP。\n'
    exit 0
fi
batch_start=$SECONDS
batch_status=0
for target in "${batch_targets[@]}"; do
    ((interrupted==0)) || exit "$interrupted"
    remaining=$((600-(SECONDS-batch_start)))
    ((remaining>2)) || { batch_status=1; break; }
    select_target "$target" || exit 1
    result="$batch_result/$target_id"
    mkdir -- "$result" || exit 1
    supervisor_timeout_seconds=190
    ((remaining>=192)) || supervisor_timeout_seconds=$((remaining-2))
    printf '开始 %s；当前项目含预检最多 %s 秒。\n' "$target_id" "$supervisor_timeout_seconds"
    timeout -k 2 "$supervisor_timeout_seconds" "$BASH" "$work/run.sh" --subject "$target_id" "$result" "$supervisor_timeout_seconds" &
    active_pid=$!
    # wait 可被重复的 INT/TERM 打断；必须持续等待同一个 supervisor 真正退出后，
    # 才能写入该目标终态和根 index。否则 timeout/subject 仍可能在后台改写结果。
    wait_supervisor
    code=$supervisor_code
    reader_started=false
    reader_command_status=''
    reader_status_source=reader-command
    if [[ -f $result/execution.json ]]; then
        execution=$(< "$result/execution.json")
        [[ $execution != *'"readerStarted":true'* ]] || reader_started=true
    fi
    if [[ -f $result/reader-exit-code.txt ]]; then reader_command_status=$(< "$result/reader-exit-code.txt"); fi
    printf '%s\n' "$code" > "$result/exit-code.txt"
    write_execution "$code"
    printf '%s\t%s\t%s\n' "$target_id" "$target_digest" "$code" >> "$batch_result/index.tsv"
    printf '结束 %s，退出码 %s；已保留本项结果。\n' "$target_id" "$code"
    ((interrupted==0)) || exit "$interrupted"
    if ((code!=0)); then batch_status=1; fi
done
exit "$batch_status"
