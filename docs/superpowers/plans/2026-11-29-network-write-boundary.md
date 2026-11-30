# URLCache 存储入口与关闭恢复实现计划

**目标：** 首次开启前已经存在的非共享 URLCache，在两个公开存储入口也遵守限写；关闭后同一对象恢复原请求的持久写入。

**架构：** 复用现有策略锁与原调用 hook，仅在存储调用入口把 Allowed 单向转换为 AllowedInMemoryOnly。既有容量账本不扩展，不在存储热路径访问磁盘或调用容量 setter。

**技术栈：** Objective-C、Foundation、Substrate；既有 macOS 原生测试与 Theos/iOS 16.5 CI。

**规格：** `docs/superpowers/specs/2026-11-29-network-write-boundary.md`；整体路径见 `docs/2026-11-29-最终落地修订方案.md`。用户已授权新方案实施和完成后的整组交付，不重复请求流程批准。

## 实施与证据

- [x] 在 `tests/cache_mode_behavior_tests.m` 增加真实 Foundation IO：先创建非 shared 对象、首次开启后覆盖两个公开入口、非空数据内存读取和关闭恢复。现阶段 verifier 校验跨进程禁写与恢复；path/URL 都由 runner 执行。
- [x] 在 `tests/run_cache_mode_behavior_tests.py` 增加固定 0.7.2-238.1 (`f1fa0bbf7d6ff50eb5633550a0d9c1345eeac28a`) 源码精准 RED，旧源码应在 request 写入跨进程持久化断言失败；保留原 memory-loss/lost-restore 反例。
- [x] 修改 `AxsCacheKeeperNetworkCache.m`：两个原存储 IMP、共用响应转换、两入口 hook。nil、关闭及已严格策略原对象透传；只转换 disk Allowed 并保留公开字段；Foundation 调用在策略锁外，hook 不改容量。配置还必须捕获所有已安装 hook 的原 IMP（容量 setter、path initializer、可用时的 URL initializer、shared setter、request/task store），任一缺失即 fail-closed。
- [x] 修改 `Cleaner.m` 与 ScanPage 状态文案，明确配置策略与真实写盘效果不是同一结论。
- [x] 增加关闭→重开→再关闭期间 request/task 两入口的策略切换测试；跨进程 verifier 检查重开限制期间的新响应没有持久化。
- [x] 比较 Hook 安装前后 request/task nil 响应的真实 Foundation 行为，并覆盖公开响应状态码、头字段、data 和 userInfo。nil 不硬编码异常类型或是否抛异常。
- [x] 增加原生编排源码回归：从生产 `MSHookMessageEx` 调用提取当前 Hook 集，要求配置门控覆盖每一个原 IMP，并按系统支持条件检查 URL initializer。Windows 原生编排测试 18/18 通过；这只是源码契约检查，不替代 Foundation 运行测试。
- [ ] 在 macOS Foundation CI 上运行精准旧版 RED 与当前 path/URL 真实 IO GREEN；Windows runner 明确报告 UNAVAILABLE/退出 2。
- [ ] 由 macOS 执行关闭后同一对象的真实持久写入恢复，以及 strict policy 与精确旧源码 RED。
- [x] 静态审查 task→request 嵌套语义：转换后的 `AllowedInMemoryOnly` 在内层入口幂等透传，无需额外线程局部状态；两个公开入口均有独立真实 I/O 用例。嵌套真实调用链仍需 macOS Foundation 验证。
- [x] 完善 fail-closed Hook 完整性门控，并增加从 `MSHookMessageEx` 安装点提取当前 Hook 集的编排回归，防止未来新增 Hook 漏加原 IMP 检查。编排测试 18 项通过；此项仅验证源码契约，不是 Hook 运行时注入验收。
- [x] 增加锁边界静态契约回归：策略锁快照仅读取 prevent 标志，响应策略/公开字段读取、响应构造及两个原 Foundation IMP 均在锁外；request/task 包装均调用共享转换。当前 Windows 编排测试 19 项通过；这不是并发或 Foundation 运行时测试。
- [x] 增加透明 Foundation 原 IMP 观察夹具：验证 prevent 时 request/task 各只转发一次经降级副本且公开字段保留；关闭后两个入口都把同一原响应对象和 Allowed 策略原样转发。Windows 编排测试将此行为纳入所需真实测试源码的结构契约；实际观察仍由 macOS Foundation runner 执行。
- [ ] macOS Foundation 行为和网络并发回归仍待执行；只有当前源码同 SHA 的 CI 通过才把本工作包标为完整。Windows 定向 runner 明确 UNAVAILABLE/退出码 2，未运行。
- [x] 执行本地适用编排/格式检查和源码门控复核：`python -m unittest discover -s tests -p test_native_orchestration.py -v` 18 项通过；Codex bundled Git `diff --check` 退出码 0。
- [x] 追加后再跑 `py -m py_compile tests/test_native_orchestration.py` 与编排测试 19 项，均通过；Codex bundled Git `diff --check` 退出码 0。
- [ ] 下载检查成功包与测试原件，记录本轮实际执行、未执行和真机剩余条件。只安排这组功能的集中验收，不要求再扫全机，也不把五私有主体列为完成。

## 2026-11-30 环境门禁复核

- 独立诊断 ZIP 打包器新增 `codesign --verify --all-architectures` 必经门禁，失败时在拆架构和归档前终止；跨平台调用/失败路径契约测试 `tests.test_diagnostic_package` 2/2 通过。该回归用模拟工具响应验证打包控制流，不是实际 Mach-O 签名验证；真实执行仍需 macOS。
- 尚未完成签名的实际 macOS 执行、URLCache Foundation IO、Theos/deb/ZIP 整组构建及同 SHA Actions；这项门禁变化不关闭以上门禁。

- Windows 启动器回归在默认 GBK 环境会因中文错误提示触发 `UnicodeDecodeError`，失败发生在业务断言前。测试 subprocess 现显式用 UTF-8 解码，避免测试进程编码环境差异造成假失败；`python tests/test_standalone_launcher.py -v` 为 1 项通过、1 项因 Windows 不支持 POSIX 原生 symlink 语义跳过。这只修复测试跨平台性，不验证手机工具的 Foundation/后台行为。
- 独立诊断 ZIP 验收新增跨平台打包器契约测试：固定 arm64/arm64e manifest 与四成员归档、错误架构和 entitlement 失败闭锁；`tests.test_diagnostic_package` 3/3 通过并接入 Actions portability job。测试模拟 lipo/otool/ldid 响应，不能替代 macOS 对真实 Mach-O/签名及 Theos 工具链的验证。
- 独立工具 Foundation/POSIX 行为套件本机明确 `UNAVAILABLE`（无 macOS/xcrun，未运行）。本机无 Theos、clang、lipo、otool、ldid，不能构建/签名/拆验 iOS arm64+arm64e ZIP。GitHub run `46332242996` 同 HEAD `19c9db0` 实际是 `schedule` 事件下的“清理旧测试包”，job 只有删除旧 Release/标签/运行记录；既不是实现构建，也不是当前工作树验证。更早成功构建 `f1fa0bb` 也不含当前 URLCache 改动。GitHub runner 列表为空，没有可用 self-hosted macOS 执行器。
- 因此独立工具行为、URLCache Foundation 与整组同 SHA Theos/deb/ZIP 仍是交付门禁。不得把 Windows 启动器测试或旧 SHA Actions 当成工具完成，也不得先推送当前未验证整组来绕开门禁。具备隔离 macOS/Foundation+Theos 执行能力后，再一次性跑当前源码原生套件、两架构签名 ZIP 验包、整组 Actions/deb 检查，之后安排真机工具运行。

## 审查重点

1. 测试对象必须在第一次开启前创建；原测试已安装 hook 后再创建的顺序不能重现遗漏。
2. 限写必须保留可用内存缓存，不能直接丢弃整个响应或把 memoryCapacity 改零。
3. 关闭后原对象透传，不读取或重建 response；更严格的调用方策略不能被放宽。
4. 不在锁内调用 response getter、构造、Foundation store 或 setter；不增加跨原生调用的全局等待。
5. 跨进程读取才是该 fixture 的持久化证据；容量数值、内存命中和回调次数不能代替。

新文件，无旧版本可备份。

- [ ] 2026-11-30 root cause from fixed Swift Foundation source: task store/get/remove use dataTask.currentRequest and no-op/return nil when absent. The real-I/O fixture had only constructed suspended tasks, so its forDataTask: assertion did not exercise storage. A controlled resumed-task NSURLProtocol fixture was drafted in the test source; still unverified until macOS Foundation runs both initializers, cross-process persistence and cancellation cleanup.
- [ ] macOS Foundation 行为和网络并发回归仍待执行；只有当前源码同 SHA 的 CI 通过才把本工作包标为完整。Windows 定向 runner 明确报告 `UNAVAILABLE`/退出码 2，未运行。
- [ ] macOS Foundation test `cache-mode-behavior` 在 SHA `fc0d39df688a32a828fd3d98d7335b73fe15ccf9` 首次执行时，测试夹具属性 `release` 与 Objective-C ARC 冲突导致编译失败；Theos/deb、ZIP、图片 SDK 矩阵均通过，但原生聚合失败且 UIKit/Release 跳过。修复只改测试信号量属性名为 `resumeGate`，回归约束已覆盖；Windows native orchestration 22/22、py_compile 与 diff-check 通过。需将修正后的当前三文件同 SHA 再推送复验，Foundation 结果仍未验证。
