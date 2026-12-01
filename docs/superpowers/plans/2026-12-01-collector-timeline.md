# 独立采集时间线：批准范围与实现计划

**目标：** 一次启动期间保存用户普通设置切换和宿主已发布回执的变化，避免只保留观察窗首末；不改设置、不发通知、不附加进程、不读业务内容。

**架构：** 沿用安全 plist reader 和现有严格投影。工具内部维护有界采样状态；ready 前首采与报告落盘，单一串行 timer 在注册/首快照/观察/容量期间持续，终态取消并 drain 后强制末采；配置是用户期望，image epoch 与 network applied 是宿主保存信号，分项记录。单调时钟定义窗口和间隙，来源时间保持原值。stat 只作变化提示，包含 dev/ino/size/mtime/ctime 纳秒，30 秒强制安全重读；每次实际读仍走 FD 与路径一致性检查。

**不变量：** 所有写入只在本次报告目录；历史回执不变成本轮效果；图片保留全部最多 16 epoch 和截断字段；不跨进程/安装/配置 epoch 相减；allowed 仅原调用转发，网络 applied 仅配置应用；无完整模式、持久恢复、私有契约或物理释放承诺。读取/采样/字节限额和真实最大间隙均输出，超限为 partial。配置快照不贴到旧宿主回执。

**预算：** 一秒轮询；配置每轮检查，固定五目标 15 个组件优先，其余来源在每轮最多 32 个组件内轮转；新增/变更配置优先一次；仅配置、image/network/host；cleanup 继续首末快照。单轮读取最多 20 MiB、全会话最多 256 MiB。时间线最多 2048 条、8 MiB，单条最多 128 KiB；只保留变化事件，超限保留计数与缺口。全 APP 首末快照和容量扫描继续保留。10 分钟普通操作窗口结束后才开始重容量遍历，容量期间继续采样，直至终态。

**文件：** 工具主 `.h/.m`、`run.sh`、`README.md`；新增 `tests/standalone_timeline_tests.m`；修改原生 runner 和 launcher 测试。本文件为新文件，无旧版本；既有文件已备份到本候选 `BK/20261201-104922-collector-timeline/`。

**验收与步骤：**

- [x] 先写真实 plist 原子替换、相同大小替换、 unchanged 跳读、定时重读、跨 epoch/进程、损坏与符号链接、输出/读预算的 Foundation 用例；旧 0927182 跑完整 collect fixture 必须精准缺少 timeline 失败。
- [x] 实现有界采样与首末/最大间隙、源时间、配置/回执分层；接入观察及容量循环和报告字节上限投影。
- [x] 更新一次启动说明与 launcher 600 秒断言；用户一轮依次正常操作，结束回传同一 report，不要求反复重跑。
- [x] Windows 执行 Python 编排/启动器与语法检查；真实 Foundation 明确 unavailable，交由主线程在同源码云端执行 RED/GREEN、现有 collector 全回归、iOS 工具签名验包。不得用静态检查替代。
- [x] 独立复核后交主线程统一整合；本代理不 commit/push，不改正在 CI 的 0927182。

**审查重点：** 旧回执/配置竞态、原子替换与链接、采样停顿、截断/reset、报告预算不漏标 partial。采用最小工具内时间线；不引入 producer 新采集 API 或后台服务。

本地证据：Python 语法通过；launcher 1 pass/1 POSIX skip；SDK 16.5 arm64 主实现与新测试对象编译 exit 0。Foundation runner 本机 UNAVAILABLE/exit 2，未执行 RED/GREEN；固定 0927182 旧源码精准 RED 已接入 runner，云端验证待主线程完成。计数预算、16 epoch 截断、真实容量期间变化、8 MiB 总输出和 256 MiB 读取预算均已写真实文件夹具；行为执行仍待同源码 macOS。


主线程hosted验证：`46567170207` / `15bae92d7cdeaae3da3b7bb64ca8f72556580f74` 的真实standalone runner于2026-12-01 03:15:53–03:17:24 UTC退出0。固定250.1精准RED、当前timeline/真实容量期变化、同长度同纳秒mtime原子替换、16epoch截断、256MiB读取与8MiB输出预算、原有全部collector回归均PASS；两项POSIX launcher均PASS。此前“压力执行待补证”已由这次执行补齐。正式合并仅选8文件且逐字节核对；最终同SHA完整CI/iOS工具包及手机运行仍是独立门。
