# 276.1 验证启动链修复计划

目标：调查 0.7.2-276.1 报告中的网络验证器启动失败，补齐同一调用链的固定失败诊断和真实回归，再统一云端构建交付。报告本身只记录 control-producer/path 在约 0.106 秒后退出 10、结果缺失、未超时、无子进程诊断；它没有记录 CLI 参数或底层拒绝原因。因此，/private 路径别名是待 macOS RED/GREEN 验证的假设，不是报告已证明的根因。沿用现有工程和已授权的整组交付，不改变五主体私有适配边界。此文件为新文件，无旧版可备份。

## 不变量和证据

- CLI 的输出只能是调用者原样提供的绝对夹具目录下 `phase-<固定阶段>.json`；不根据尚未存在的结果文件决定路径等价。核心仍验证归属、目录权限、遍历、符号链接及安全原子发布。
- CLI 拒绝发生在缓存操作之前；只输出固定 reason 和构建/阶段/PID 身份，不输出参数、用户路径或任意 stderr。监督器只接受匹配身份且在固定枚举内的失败；stdout 不能替代落盘验收阳性。
- 完整报告已 finished/partial，完成标记已落盘；1137/1138 容量根成功，唯一权限错误如实保留。没有当轮的图片限制/恢复验收，不用旧回执证明新能力。
- Apple 官方 `standardizingPath`：只有去掉 `/private` 后仍指向已存在对象才移除前缀。参考 https://developer.apple.com/documentation/foundation/nsstring/standardizingpath 。官方JSON原件随分析证据归档。

## 实施与验收

- [x] 增加 macOS 集成回归：真实 CLI 使用 `/private/tmp` 下已存在目录和未存在输出；以旧 d594a4f main 建立预期 RED，要求 exit 10 且夹具无写入。Windows 尚不能执行这项测试。
- [x] 更新 main 输出契约，复用核心统一结果身份生成固定 CLI 拒绝 JSON，监督器加入有限 reason。
- [x] 增加真实 CLI 与监督器完整 path/url 八阶段及失败路径断言，覆盖独立 PID、结果/stdout 一致、夹具清理、固定失败原因和不泄露路径；这只是测试代码已编写，行为仍待 macOS 执行。
- [x] 本地打包回归 7/7、Python 语法检查与 diff 空白检查通过；Windows 原生 runner 返回 unavailable (exit 2)，无 Apple Foundation/xcrun。
- [x] 独立复核发现清理阶段中间目录存在身份 TOCTOU 缺口；已在 cleanup 按 inventory 保存并逐级 fstat/match 每个祖先目录后再 unlink，且加入 check-implementation 静态门。
- [ ] 在新提交的精确 SHA 上运行 macOS 原生 RED/GREEN 和完整 Actions；核验 SDK/UIKit/Theos、deb 与诊断工具 ZIP。同 SHA 成功后再检查 Release 产物。
- [ ] 更新诊断→修复→测试→真机剩余矩阵及项目记忆；完整云端复核后集中交付。

## 重点边界

对已有输出、/private别名、未知选项/重复选项、输出逃逸、目录遍历、任意祖先链接分别验证。清理对每个已记录中间祖先目录做身份复核；报告的失败原因只有 nonzeroExit，新的 macOS 测试若证明路径差异可稳定复现，才能把它确认为本故障根因，否则重新从真实 RED 证据定位。测试阳性仅为 macOS 算法/编排，不声称设备系统 Hook 或私有适配通过。
