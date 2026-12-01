# 252.1 后最终交付实施计划

> 执行方式：沿用当前会话和已授权整组交付；按任务推进并独立复核。实施时使用 test-driven-development、verification-before-completion；当前运行环境支持时再使用 subagent-driven-development，能力不可用由主流程复核，不猜测模型或安装依赖。

**目标：** 在已证实的图片 SDK 清理/限写基础上，补齐同实例关闭恢复、真实持久化与五主体适配的关键缺口，最后一次集中验收。

**架构：** 保留生产策略唯一入口与现有采集器。独立验证工具只在自身专属夹具目录运行自造数据，复用生产 URLCache 实现及系统 Hook 库；APP 实际行为和私有契约单列，不把夹具通过等同宿主适配。所有新增能力先通过开发侧验证，再安排手机操作。

**技术栈：** 现有 Objective-C/Theos、SDK16.5、RootHide、arm64/arm64e，Windows 本地只做可运行项；Apple Foundation/UIKit/编译由 GitHub hosted macOS 完成。

**规格：** `../../2026-11-29-最终落地修订方案.md`、`2026-11-29-network-write-boundary.md`；参考仓库判定见 `../../2026-12-01-iOS开发参考仓库复核.md`。

## 基线与本轮决定

252.1/b250628 已有同 SHA 全套开发验证，手机两份报告正常终态。彩云天气和米家图片 SDK 有非空拦截/清理阳性；关闭后新实例放行，不等于同实例恢复或持久写盘。Apple Music 单根 EPERM 是全机容量权限缺口，不是用户用过该 APP，也不构成重采或扩大权限的理由。

当前候选在 `tmp/final-landing-candidate`；主工作区混有未整理改动。先在候选实施，不 reset/覆盖主工作区，不将旧测试夹具带回。新方案随下一个完整功能工作包提交，不为文档单独发布插件。

## 全局约束与审查重点

- 新夹具只读写自己的唯一目录，自造 128KiB payload，禁止业务内容、线上请求、全局配置修改、APP 私有目录删除或进程附加。
- 使用生产实现和实际系统接口；设备构建排除 `tests/include/substrate.h` 的桌面 shim、dladdr 测试替身，缺实际 Hook 依赖即失败。
- 超时、进程变化、读取失败、版本失配、未触发均不得记 pass；allowed/applied/容量零分别不代表持久写入、实际生效、已清理。
- 两个重叠报告只取各自证据，不累加累计计数；同实例恢复要求模式变化前后同一个生产实例/对象；新实例单列。
- 私有范围先核宿主事务、引用与保留集合；方法存在/类名/占用大不足以调用或删除。历史被拒任务不改通道重试。
- 一次手机会话是单次部署和统一汇总，不承诺一个瞬时快照或工具自动操作所有第三方界面。每个请求的字段必须在开发侧有生产者和验证。

## 工作包 A：让恢复和持久化可以被验证

**现有文件：** `AxsCacheKeeperNetworkCache.m/.h`、`tests/cache_mode_behavior_tests.m`、`tests/network_cache_tests.m`、`tests/run_cache_mode_behavior_tests.py`、`tools/diagnose/{main.m,run.sh,package.py,README.md}`、`.github/workflows/build.yml`。
**拟新增：** `tools/verify/{Makefile,main.m,AxsCacheKeeperNetworkVerification.h,AxsCacheKeeperNetworkVerification.m}`、`tests/network_device_verification_tests.m`、`tests/test_network_verification_package.py`。这些目前不存在，不当现成功能交付。

- [ ] A1：从已通过的 Foundation 用例抽出无桌面替身的自有夹具；接口为 `NSDictionary *axs_cachekeeper_verify_network(NSString *fixtureRoot, NSString *phase, NSString *initializerKind)`，phase 为 producer/verifier，initializerKind 为 path/url。测试限制时无法跨进程读到、关闭后可读到；超时必须失败，未 hook 阳性对照必须先通过。
- [ ] A2：producer 在首次启用前创建对象，在同一进程、同一对象依次执行允许→限制→关闭；request/task 两入口均用非空数据，限制阶段内存可读。verifier 作为新进程只检查结果，不能替 producer 完成关闭切换。记录 source SHA、系统版本、架构、对象在本进程内的稳定标识与阶段结果。
- [ ] A3：iOS 链接现有设备提供的实际 Hook 库并构建双架构；不复制或装入旧 Substrate 库。先以同设备身份/依赖检查失败为可观察结果，不能假设 CLI 可直接代替宿主。独立夹具只验证设备系统环境中的生产核心，不宣称目标 APP 实际注入通过。
- [ ] A4：由单次启动入口执行自测、读回并合入同一份报告；首阶段失败即写明确终态与原因，已完成项可复用。仅本次夹具目录允许收尾清理，根路径/符号链接/失败保留规则需有反例。复用现有只读采集器，避免第二份配置 writer 或插件内向导。
- [ ] A5：macOS 定向原生测试与包检查先通过，新增设备构建纳入完整 Actions，同 SHA deb/工具都检查。若 iOS 自有夹具无法可靠实现，停在 A1/A3 明确失败输出，不能拿修改后的工具要求用户反复试。

**通过条件：** 开发侧能证明所有正负测试判定可靠，设备工具可验证同对象限制/恢复及跨进程持久化；实际手机运行前仍标设备未验证。图片 SDK 的同对象恢复继续沿用现有真实 SDK 集成用例，宿主内关闭后的行为交由最后一次集中验收，不扩展高频 writer 的磁盘扫描。

## 工作包 B：五个私有主体逐项转成可实施契约

**现有入口：** `AxsCacheKeeperGurd{Source,Runtime,Cache}.m`、`AxsCacheKeeperImageLegacySource.h`、`AxsCacheKeeperImageCacheRuntime.m`、`AxsCacheKeeperImageCache.m`、现有安装/资源身份及 `scripts/device_collection_batch.py`。不把批次中的 adapter 名称当作已经有执行器。

- [ ] B1：先对已有原件与当前安装版本核对，产出一张固定字段表：bundle/build/UUID/架构/SHA、owner→根目录→串行队列、清理入口及完成语义、writer 列表、保留条件、关闭恢复、来源位置、状态和下一实现决定。只列新缺口，不再重做全机容量或方法数量清单。
- [ ] B2：采用参考仓库的证据交叉核对方法与格式阴性测试。优先分析 Gurd 当前版本、QQ/京东普通图片管理；Swiftgram 与百度主体独立推进，有依据的一项不等待其他项。任何未知字段明确未知，不补猜测。

| 主体 | 需要的最小依据 | 有依据后实现什么 | 验收 |
|---|---|---|---|
| Gurd 41.3.0/413036 | 当前匹配实现、真实 owner/root/setup、保留叶/load/lockChannels 与删除时同步 | 调宿主管理事务，在真实可清范围续采；已有 partial 下界保持 | 连续两次非空 op submitted，before/after complete，保留项不变；完整 writer 限制另验 |
| QQ 9.3.86 | 同版普通缓存根、owner/queue、同步及异步 writer/clear 语义 | 普通图片独立适配，聊天文稿与必要附件保留 | 两 writer 非空限写、清理、关闭恢复和失败回调 |
| 京东 171240/16.1.90 | 匹配 writer/clear/path/callback 正文，normal/permanent/customPaths 边界 | 旧式单 owner 普通缓存管理，永久/只读保留 | 普通资源非空前后、并发/回调、保留根不变 |
| Swiftgram 13.0/319 | 匹配 ABI 与 AccountContext/MediaBox 管理入口、引用/消费者/索引及取消规则 | 通过宿主原生存储事务桥接 | 清理与索引一致、活消费者/保留资源不损、取消安全 |
| 百度 13.37.5 | 宿主支持的可淘汰事务、离线/上传/唯一副本/完整引用与重取规则 | 只接宿主可恢复资源管理；不裸删数据库/WAL | 非空回收、引用一致、离线/上传/登录保持；没有事务则保持未完成 |

- [ ] B3：每项契约满足后先编写有用的失败用例：身份升级、未知保留集合、owner 失效、并发写/删、取消/重复回调、关闭恢复；随后实现，再用匹配代码/夹具验证。只通过假对象测试不能标真实宿主已验证。
- [ ] B4：如静态资料仍缺活对象/事务字段，先写明确采证范围与可运行实现并验证；仅对当前允许且有授权的独立任务安排手机输入。现有全机报告、MonkeyDev 安装或改用 SSH 均不能填补该事实。被拒的旧任务保持停止，不将旧拒绝扩大为所有本地分析禁令。

**可交付结果：** 每项要么实现并列明验证范围，要么给出精确缺失字段、可接受来源和受阻的具体能力；后者保持未完成，不能以“已找到路径”结案。三仓库不是五 APP 缓存适配代码库，不能预先保证所有主体可安全实现。

## 工作包 C：整组验证与发布

- [ ] 审查此次 diff 与混合主工作区，只纳入实际整组变更；修改前按根 BK 备份，临时产物在 tmp，必要源/测试/方案入 Git。
- [ ] 本地运行可执行的 Python 编排/包检查。macOS 执行 `python3 tests/run_cache_mode_behavior_tests.py`、`python3 tests/run_standalone_diagnostics_tests.py`、受影响私有/图片套件；新增定向测试必须有精确 RED/GREEN。Windows UNAVAILABLE 不算通过。
- [ ] 整组实现和可执行测试完成后统一 commit/push；跟进同一 SHA 的 `python3 tests/run_native_tests.py --output tmp/native-results`、图片 SDK 矩阵、`python3 tests/run_ui_tests.py`、Theos 和新工具构建。
- [ ] 下载核验 deb/工具的版本、SHA、架构、签名依赖、成员和 Release 元数据。完整成功后才给用户包与一张具体操作单；CI 失败由开发侧修，不让用户替开发试错。

## 工作包 D：用户最后集中操作（现在不用做）

1. 收到经过 C 验包的工作包后安装，启动工具一次；工具先自动做其自有夹具测试和当前就绪检查。先报告哪些目标可验，未实现/未就绪的目标不要求用户去操作。
2. 选此前有稳定阳性写入的米家验证剩余关闭恢复。开始前完成新插件加载，正式限制→关闭阶段只切后台回设置，保留 APP 进程，不从多任务划掉、不重启、不重新安装；系统自行更换实例则记录缺口，不连续重试。
3. 顺序：只清理模式产生非空缓存→按正常后台行为触发清理→限制并清理后做同类非空动作→关闭该 APP 开关后回原 APP 做同类动作。此轮专测缺口，不要求每个 APP 四模式各跑十分钟；自动模式已有本次正向证据。
4. 本轮真正新增并就绪的私有适配逐个做指定动作，动作由完成实现后的操作单提供。正常查看登录状态、既有草稿/上传/离线内容是否完好即可，不上传这些内容。工具汇总回执，不能自动替用户确认全部业务数据。
5. 一次导出单份报告及简短体验结果，仍放 `packages/采集报告`。工具若明确失败或长时间无进度，开发侧使用已有报告定位，不先要求再开一轮。iOS17/卸载恢复另需对应环境与明确卸载安排，目前保持外部条件。

**现在用户要做的事：** 暂无，无需再次采集、逐 APP 设置或连接 SSH。开发侧先完成 A 与 B 的可执行项；需要外部依据时只说明一项具体输入和用途。当前只完成方案与参考源码复核，A/B 新功能和新工具尚未实现，不把计划写成完成状态。

新文件，无旧版本可备份。任务内不逐项提交，按项目整组交付约定覆盖通用技能的频繁 commit 建议。

## 2026-12-01 实施进度（开发候选，尚未交付）

工作包 A 的生产核心复用夹具、四阶段 CLI、八进程编排、单次启动报告整合、成功自造夹具清理、设备双架构构建配置和合包检查已写入当前候选。`tools/verify/` 只运行自造 URLCache 数据，设备链接已有系统 Hook 库；不改变 APP 配置或为五主体启用未知执行器。启动先显示等待，观察首样本落盘后才提示操作；自测失败仍保留只读报告并明确不能做功能验收。

源码独立审查修复原始 `..` 路径、成功夹具收尾、缺验证器静默跳过以及 CLI 反例身份问题。已执行 Windows 包编排10/10、launcher1通过/2个POSIX跳过、native编排23通过/1缺Node跳过、image编排4/4、精确失败控制6/6、AST与shell语法检查；包测试使用受控外部命令输出，不是iOS构建证明。两个新Apple runner真实返回2/UNAVAILABLE，精准行为RED/GREEN尚未运行。

B1/B2 已有逐主体可追溯字段与输入边界，见 `../../2026-12-01-五主体适配契约与实施边界.md`。Gurd当前版本匹配与保留事务、QQ同步/异步共同保护域、京东正文及普通/永久路径语义、Swiftgram活ABI/引用/索引事务、百度明确可淘汰事务仍缺，B3/B4执行器和宿主验收未完成。

环境恢复后，已将28文件候选上传到既有 `diagnostic/urlcache-native-1e9c550-20261201`，提交 `ad672ddec9d17234a6f714f741a77f80d923230e`，完成第253轮完整云验证；main仍为b250628，未发布Release。本轮结果：采集相关94项通过；65原生组中64通过，新增verification-session包含精准旧版RED、真实八子进程、失败保留和启动握手；network-device-verification停在缺实现红例链接，后续实际缓存变异行为尚未运行。六SDK中五个版本各41项GREEN及1项精准RED通过，5.18.11在上游SDK编译600秒超时，未执行产品断言；UIKit因原生失败跳过。

Theos插件及双工具构建、云端验包成功；下载后核对GitHub artifact SHA及逐成员字节，独立检查deb18成员、五个二进制十个arm64/arm64e切片、版本/SHA、依赖、CodeDirectory代码页及XML/DER权限绑定均通过。上述仅证明253候选构建和相应测试，不能代替完整行为、手机加载或五主体适配。

集中修复范围：缺实现红例仅对其weak_import符号允许未定义并保持运行时精确NULL断言；SDK测试超时保存已捕获输出并将阶段写为timeout后继续抛错；更新双工具构建说明。没有放宽产品契约、测试预算或共享进程监督。最终修复提交仍须重新跑同SHA完整原生/UIKit/SDK/Theos和产物核验；C/D保持开放，现在不要求用户重复手机操作。
