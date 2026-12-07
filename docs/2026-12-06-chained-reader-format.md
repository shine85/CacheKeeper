# Shell 读取器 chained fixups 格式边界

本次只扩展自有读取器的文件格式兼容。未连接设备、未执行或反编译第三方镜像，未删除 APP 数据，读取器实现本身不连接设备；最终定向包由同批次封装器生成。本文为新文件，无旧版本可备份。

## 格式依据

固定 Apple dyld 源码：[fixup-chains.h，fd8d0c4d52320ebf64db34f3cb280310d905c5ae](https://github.com/apple-oss-distributions/dyld/blob/fd8d0c4d52320ebf64db34f3cb280310d905c5ae/include/mach-o/fixup-chains.h)。`LC_DYLD_CHAINED_FIXUPS` 的 payload 声明 starts 表和每段的 `pointer_format`；仅 Mach-O load command 不能证明实际指针格式。

支持 `DYLD_CHAINED_PTR_64=2` 和 `DYLD_CHAINED_PTR_64_OFFSET=6` 的 rebase：36 位目标、8 位高字节、7 位保留、12 位 next、1 位 bind；next 的单位为 4 字节，支持合法 next=4 的重叠节点，并按重叠原字节一致性验证。当前技术地址只接受 high8=0。类型 2 目标为 VM 地址，类型 6 相对镜像首段 VM 地址。必须沿 starts/page_start 的完整页链证明节点成员，不能把所有 64 位整数掩掉高位当指针。

bind 节点只用于验证 next 并继续遍历，不尝试名称绑定；目标字段需要 bind 时明确失败。未知格式（含 ARM64e/auth）、非零版本/压缩格式、未知 imports_format、非零保留位、tagged 地址、多链页、跨页 next、相互重叠 starts 记录及缺前驱字节均不推测支持。raw 字段只在已验证页链证明其不是链节点后保留原解释。两种解析器分别运行于桌面 Python 与已有 Bash/AWK，测试对同一合成镜像交叉回放。

## 当前报告事实与预算

`packages/采集报告/result-MyVcKYYB/gurd-current/receipt.txt` 的 23,656 字节头声明 chain payload 在偏移 1,011,679,232、长 505,744 字节；报告没有这些 payload 字节，因此实际 `pointer_format`、page_size、starts 内容和方法链仍未验证。不能将本地通用支持称为该版本 Gurd 已兼容。

当前头的六个技术节、函数起始表和 chain payload 合计 133,962,066 字节；旧 128 MiB 限额只余 255,662 字节。指针扫描为解释页链而扩展到节首尾所在页，4 KiB 页新增 13,072 字节，16 KiB 页新增 58,128 字节；另有头重验和选中页证明读取，旧额度无法可靠容纳。扫描上限统一为 160 MiB，仍只读命名技术节、必要边界页、选中节点页和声明元数据；180 秒、8 MiB 导出、单正文 8 KiB/总正文 64 KiB 不增加。任何额度不足继续显式失败，未知实际链分布不能假定满足时间或导出额度。

## 已执行与待验

最终新格式 10 项测试实际运行通过（35.626 秒），含 PTR_64/PTR_64_OFFSET、绝对/相对方法、90 类跨页真实 Bash→receipt→consumer 回放，unknown/auth 格式、bind 目标、坏 next、truncated、段映射错配、reserved/tagged 和缺证明拒绝；共享 Mach-O 25 项回归通过。合成测试只证明自有格式实现。完整大规模 chained 性能、当前 Gurd 格式、设备执行及产品缓存契约仍未验证。

选中页证明中连续及重叠节点合并为紧凑范围，有间隙时分段，不导出整页无关字节。读取器对所有非终态回执行计数，99,998 条时明确停止并预留 STATUS/BUDGET 两条；避免 8 MiB 内大量小范围导致桌面 100,000 条上限整体拒绝。
