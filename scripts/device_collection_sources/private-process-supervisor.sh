# 新文件，无旧版本可备份。由封装器嵌入 run.sh，两个采集入口共用监督边界。
ck_active_jobs() {
    # 仅在命令替换内调用；前台取消不能破坏这份本地快照。
    trap '' HUP INT TERM
    jobs -pr
    jobs -ps
}
ck_job_is_active() {
    local owned=$'\n'$(ck_active_jobs)$'\n'
    [[ $owned == *$'\n'"$1"$'\n'* ]]
}
ck_signal_owned_job() {
    local signal=$1 pid=$2
    if [[ -n $pid ]] && ck_job_is_active "$pid"; then kill -"$signal" "$pid" 2>/dev/null || :; fi
}
ck_supervisor_main() {
    local state=$1 seconds=$2 command_pid='' command_code=125 pending=0 epoch=0 waited
    shift 2
    [[ $state == "$work"/result-????????/*/supervisor && -d $state && ! -L $state && $(realpath "$state") == "$state" ]] || exit 125
    set +m
    # set -m 的异步 job 必须以本进程为组长；验证失败时不启动任何采集。
    kill -0 -- -"$$" 2>/dev/null || exit 125
    ck_cancel_supervised_command() {
        pending=1
        epoch=$((epoch+1))
        ck_signal_owned_job TERM "$command_pid"
    }
    trap ck_cancel_supervised_command HUP INT TERM
    # 内层 timeout 不另建组，所有受控后代始终留在当前 owner 的专属组。
    timeout() { command timeout --foreground "$@"; }
    export -f timeout
    # 受控发布故障不能让组长先退出；根将按既有期限回收仍有锚点的组。
    if ! printf '%s\n' "$$" > "$state/ready"; then while :; do sleep 1 || :; done; fi
    if ((pending==0)); then
        # 总宽限仍为两秒；预留半秒让根验证状态并终止剩余后代。
        command timeout --foreground -k 1.5 "$seconds" "$@" &
        command_pid=$!
        if ((pending!=0)); then ck_signal_owned_job TERM "$command_pid"; fi
        while :; do
            waited=$epoch
            if builtin wait "$command_pid"; then command_code=0; else command_code=$?; fi
            ((epoch!=waited)) || break
            if ! ck_job_is_active "$command_pid"; then
                if builtin wait "$command_pid"; then command_code=0; else command_code=$?; fi
                break
            fi
        done
        command_pid=''
    else
        command_code=143
    fi
    if printf 'CK_SUPERVISOR_V1 %s %s\n' "$$" "$command_code" > "$state/complete.pending"; then
        mv -- "$state/complete.pending" "$state/complete" || :
    fi
    # 保持组长存活，根进程读取真实状态后再对仍有锚点的组执行 KILL。
    while :; do sleep 1 || :; done
}
ck_start_supervisor() {
    local directory=$1 seconds=$2
    shift 2
    active_state="$directory/supervisor"
    mkdir -- "$active_state" || return 125
    set -m
    "$BASH" "$work/run.sh" --supervisor "$active_state" "$seconds" "$@" &
    active_pid=$!
    # 计时器必须是可直接回收的外部进程，不能落入同名函数的包装子 shell。
    command sleep "$((seconds+2))" &
    active_clock=$!
    set +m
    cancel_clock=''
    if ((interrupted!=0)); then ck_signal_owned_job TERM "$active_pid"; fi
}
wait_supervisor() {
    local wait_epoch physical=125 magic='' owner='' command_code='' extra='' valid=0
    local ready='' completion='' failure=supervisor-protocol clock poll_code poll_jobs
    supervisor_cleanup_confirmed=1
    while [[ ! -f $active_state/complete ]]; do
        if ((interrupted!=0)) && [[ -z $cancel_clock ]]; then set -m; command sleep 2 & cancel_clock=$!; set +m; fi
        # 轮询共享一个快照；实际发信号仍通过 ck_job_is_active 即时核验。
        poll_jobs=$'\n'$(ck_active_jobs)$'\n'
        if [[ $poll_jobs != *$'\n'"$active_pid"$'\n'* ]]; then failure=supervisor-cleanup-unconfirmed; break; fi
        if [[ $poll_jobs != *$'\n'"$active_clock"$'\n'* ]] ||
           { [[ -n $cancel_clock ]] && [[ $poll_jobs != *$'\n'"$cancel_clock"$'\n'* ]]; }; then
            failure=supervisor-completion-deadline
            break
        fi
        if sleep 0.02; then :; else
            poll_code=$?
            if ((interrupted==0 || poll_code<128)); then failure=supervisor-poll-failed; break; fi
        fi
    done
    if [[ -f $active_state/ready && ! -L $active_state/ready && -f $active_state/complete && ! -L $active_state/complete ]] &&
       (( $(stat -c %s "$active_state/ready") <= 32 && $(stat -c %s "$active_state/complete") <= 64 )) &&
       IFS= read -r ready < "$active_state/ready" && IFS= read -r completion < "$active_state/complete" &&
       [[ $ready == "$active_pid" ]] &&
       (( $(stat -c %s "$active_state/ready") == ${#ready}+1 && $(stat -c %s "$active_state/complete") == ${#completion}+1 )); then
        IFS=' ' read -r magic owner command_code extra <<< "$completion"
        if [[ $magic == CK_SUPERVISOR_V1 && $owner == "$active_pid" && $command_code =~ ^(0|[1-9][0-9]{0,2})$ &&
              -z $extra && $completion == "CK_SUPERVISOR_V1 $active_pid $command_code" ]] && ((10#$command_code<=255)); then valid=1; fi
    fi
    # 只有仍由当前 Bash 持有的活 job 才可作为组锚点，异常协议也必须有界回收。
    if ! ck_job_is_active "$active_pid" || ! kill -KILL -- -"$active_pid" 2>/dev/null; then
        valid=0
        failure=supervisor-cleanup-unconfirmed
        supervisor_cleanup_confirmed=0
    fi
    if ((valid==0)); then printf 'failure\t%s\n' "$failure" >> "$result/installation.tsv"; fi
    for clock in "$active_clock" "$cancel_clock"; do
        [[ -n $clock ]] || continue
        ck_signal_owned_job KILL "$clock"
        if builtin wait "$clock"; then :; else :; fi
    done
    while :; do
        wait_epoch=$interrupt_epoch
        if wait "$active_pid"; then physical=0; else physical=$?; fi
        ((interrupt_epoch!=wait_epoch)) || break
        if ! ck_job_is_active "$active_pid"; then
            if wait "$active_pid"; then physical=0; else physical=$?; fi
            break
        fi
    done
    supervisor_code=125
    if ((valid==1 && physical==137)); then supervisor_code=$((10#$command_code)); fi
    active_pid=''
}
if [[ ${1:-} == --supervisor ]]; then
    (($#>=4)) || exit 125
    shift
    ck_supervisor_main "$@"
    exit 125
fi
