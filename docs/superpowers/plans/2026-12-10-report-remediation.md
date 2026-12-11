# 272.1 手机报告诊断修复计划

新文件，无旧版本可备份。范围沿用已授权的报告驱动整组修复；不采新设备、不放宽未验证的宿主契约。

## 已核事实

- 原报告 SHA256 52264970ab5848c91403b6bd1c6f5c11643968627afa6e5791a7b00100ef85c4，工具 0.7.2-272.1 / feb630d；状态 running/observing，时间线仅约97秒。没有完整观察、容量终态、关闭恢复或卡顿调用栈。
- control-producer 约0.112秒退出1且resultMissing。监督器把stdout/stderr重定向至/dev/null；验证器在确认自有目录前失败不会写phase文件。确切子进程失败原因已不可从本文件还原。
- QQ已升级9.3.95/9.3.95.616，受审契约是9.3.90/9.3.90.610。hostIdentity拒绝属未适配新版，不修改固定指纹强行放行。
- 百度当前272.1普通图片同一processAlias2/owner1确有19文件、1021018逻辑字节到0；未有prevent/disabled恢复完整对照。米家image/host/network仍为252.1，不能认作272.1自然owner验收。
- 自检失败在目标就绪函数首行返回，掩盖上述独立目标原因。

## 不变量与实现

1. 自检通过始终要求安全落盘JSON、精确source/version/scope/phase/initializer、实际PID、独立进程身份及零退出；stdout不能代替任何阳性证据。
2. 监督器以非阻塞pipe持续有界读取ckverify stdout。只在结构化失败JSON身份与实际子进程相符、reason属于验证器48项固定技术原因白名单时导出窄技术字段；未知ASCII令牌/非JSON/溢出不导出原文。保留真实退出码与resultMissing，不改失败为成功。
3. 目标能力记录保留全局selftest阻塞，并独立记录targetEvidenceReason和blockingReasons。selftest失败时ready/observation仍为空。
4. 回归覆盖：早失败无文件、stdout假阳性、身份不符、无效/大输出、超时/信号/真实退出、目标版本/旧producer与selftest同时失败。

## 执行

- [x] 已增补真实POSIX子进程和目标评估断言。runner对固定feb630d执行精准RED，另在临时副本复现宽松ASCII过滤；白名单区段固定SHA、前后缀及工作源字节断言锁定变换范围。实际Apple RED/GREEN待云端执行。
- [x] 已修改监督器与目标报告；不动清理/限写策略、私有契约或设备。
- [x] 2026-12-11当前树Windows诊断/报告/打包40项通过，iOS16.5 arm64与arm64e共6次严格语法通过。Apple runner实际退出2 UNAVAILABLE，未执行行为；语法记录tmp/report-remediation-20261211/syntax-whitelist.json。
- [x] 独立只读复审无Critical/Important；生产48项原因与导出白名单集合完全一致，超时/信号、持续输出、回收与FD稳定均有断言。
- [ ] 整组提交推送、跟进同SHA Actions实际RED/GREEN、整体验证与验包；记录手机仍需的验证范围。

## 剩余产品条件

本修复只恢复诊断可见性。网络设备失败本因、QQ新版契约、米家当前producer、百度限写/关闭落盘、照片卡顿，以及Gurd/Swiftgram/百度主体事务和京东受限路线仍须分别闭合。不得把报告修复称五主体全部完成。
