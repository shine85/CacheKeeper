#!/bin/sh
# 新文件，无旧版本；手机一次入口只保存已有 reader 的原始结果。
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi
set -uo pipefail
set +x
set +v
work=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
cd -- "$work" || exit 2
result=$(mktemp -d "$work/result-XXXXXXXX") || exit 2
finish() {
    local code=$?
    trap - EXIT
    printf '%s\n' "$code" > "$result/exit-code.txt" || return 2
    printf '采集已结束，退出码 %s。请保留整个结果目录：%s\n' "$code" "$result"
    if (( code != 0 )); then
        printf '本轮未完整采集。请把整个结果目录交回开发侧，无需重复运行或手工检查字段。\n'
    else
        printf '固定读取已结束，技术内容完整性由开发侧审核；请交回整个结果目录。\n'
    fi
    return "$code"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
: > "$result/receipt.txt" || exit 2
printf '正在校验并运行固定技术读取。结果目录：%s\n' "$result"
verify_payload() {
    local line name seen='|'
    [[ -f SHA256SUMS ]] || { printf '缺少 SHA256SUMS。\n' >&2; return 1; }
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ ! "$line" =~ ^[0-9a-f]{64}\ \ (recipe\.json|collect\.sh|run\.sh)$ ]]; then
            printf '运行校验清单包含未知或无效条目。\n' >&2
            return 1
        fi
        name=${BASH_REMATCH[1]}
        [[ "$seen" != *"|$name|"* ]] || { printf '运行校验清单存在重复条目。\n' >&2; return 1; }
        seen+="$name|"
    done < SHA256SUMS
    for name in recipe.json collect.sh run.sh; do
        [[ "$seen" == *"|$name|"* ]] || { printf '运行校验清单缺少 %s。\n' "$name" >&2; return 1; }
    done
    sha256sum -c SHA256SUMS
}
verify_payload > "$result/stderr.txt" 2>&1
code=$?
if ((code!=0)); then
    printf '工具文件校验失败，尚未执行采集。\n' >&2
    exit "$code"
fi
bash collect.sh > "$result/receipt.txt" 2> "$result/stderr.txt"
exit "$?"
