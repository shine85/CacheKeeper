# 252.1 后最终交付实施计划

> 执行方式：沿用当前会话和已授权整组交付；按任务推进并独立复核。实施时使用 test-driven-development、verification-before-completion；当前运行环境支持时再使用 subagent-driven-development，能力不可用由主流程复核，不猜测模型或安装依赖。

**目标：** 在已证实的图片 SDK 清理/限写基础上，补齐同实例关闭恢复、真实持久化与五主体适配的关键缺口，最后一次集中验收。

**架构：** 保留生产策略唯一入口与现有采集器。独立验证工具只在自身专属夹具目录运行自造数据，复用生产 URLCache 实现及系统 Hook 库；APP 实际行为和私有契约单列，不把夹具通过等同宿主适配。所有新增能力先通过开发侧验证，再安排手机操作。

**技术栈：** 现有 Objective-C/Theos、SDK16.5、RootHide、arm64/arm64e，Windows 本地只做可运行项；Apple Foundation/UIKit/编译由 GitHub hosted macOS 完成。

**规格：** `../../2026-11-29-最终落地修订方案.md`、`2026-11-29-network-write-boundary.md`；参考仓库判定见 `../../2026-12-01-iOS开发参考仓库复核.md`。

## 当前执行顺序：2026-12-07 整组落地

**2026-12-09 #270 当前检查点。** `a27ae22318386a65b237a0970ba978af7f0b5714` 的完整 Actions `48284710624` 已结束：原生 69/69、六个真实动态 SDK、集中采集、Theos 双架构与产品/独立工具验包通过；UIKit 正常实现 171 例中 170 通过、1 失败、0 跳过，三组基线共四个预期精确 RED 通过。唯一失败是 `testAncestorDepthAndWeakOwnership` 在移除 owner 后立即断言弱引用清空；9 套中 8 套通过，Search/XCUI 返回 65。全部进程组已收尾、归档 complete，Release 跳过，不交手机验收。证据保存在候选 `tmp/production-execution-20261207/cloud-270/`。

QQ 当前行为和四个精确 RED 已实际闭合：大块不可变 NSData 的系统类为 OS_dispatch_data，只有增加公开 dispatch 符号镜像锚后才接纳；撤销该来源、同步误报非空、异步已知字节归属丢失、ARC 异常不释放四种变异均命中各自断言。这证明自造 Foundation/队列/文件行为，仍不代替 QQ 自然宿主验收。

搜索失败的机器码对照显示：ARC 异常清理改变 weak getter 调用后的返回值握手布局，运行时允许临时引用保留到 autoreleasepool 结束；没有证据证明生产出现强引用环。当前局部修正仅把被测新 probe 的创建、绑定、真实记录及释放置于明确池内，池外仍严格断言 weak 为 nil，保留所有祖先截断断言。新增实际 root 属性 weak→strong 的精确反例和当前完整 SearchProbe 回归；Apple 红绿及整套 UIKit 尚待，不提前称修复通过。

Swiftgram 推进到固定公开 `Postbox/MediaBox` 真实源码实验：完整真实依赖在自有目录运行非空读回、keepResource 保留/解除、低层索引关系、取消与 unlink 失败行为。四项测试如观察到不安全语义，汇总明确记录限制，`productionContractComplete=false`；不把测试退出 0 变成可用于生产的事务。实验使用现有工作流的显式 `swiftgram_host_only`，产品/发布作业全部排除，保持原并发组；完整产品验证结束后才触发同 SHA 实验，防止误取消。活账号取得、安装版 ABI、业务引用和安全事务仍未闭合。

**2026-12-09 #268/#269 历史开发验证。** 同验证分支已完成 #268（`ae4c8f4`）与 #269（`05505c9`）完整构建：六个真实图片 SDK、Theos 产品及独立工具构建/验包均成功；Apple 69 组各有 68 组通过，唯一 QQ 来源行为失败使 UIKit 跳过。这两次不是整体成功包，不交手机验收。ARC 异常释放、逐 writer 回执、QQ 同 owner 恢复分析、多目标就绪增补/撤回及窗口结束通知已有实际对应证据；百度普通图片同 owner 恢复消费已补齐并通过离线正负例，宿主效果仍待证。

#269 的当前实现首先运行，明确输出大块不可变 `NSData` 的实际类为 `OS_dispatch_data`，class 和 length IMP 均不属于原 Foundation/CoreFoundation 两镜像，导致已知字节被当成未知而放行；仅增加长度样本不足以修复。固定官方依据为 [Apple libdispatch 1173.0.3 data.m](https://github.com/apple-oss-distributions/libdispatch/blob/1bb84cfa3130206e6959d00617cccce4e4d3eff0/src/data.m#L23-L34) 的 NSData 桥接，以及同文件第 128 行和 [data.c 第 311 行](https://github.com/apple-oss-distributions/libdispatch/blob/1bb84cfa3130206e6959d00617cccce4e4d3eff0/src/data.c#L311-L314) 的长度语义；该公开版本不冒称当前系统版本。修正只为自造 NSData 工厂样本增加 `dispatch_data_get_size` 符号确定的 libdispatch 镜像，继续 exact class/length IMP 校验，数组和字符串不扩大来源。自定义 NSData 与被替换 length 必须零调用拒绝；当前完整行为先运行，再执行撤销 dispatch 来源及原三个精确反例。后续 #270 已证 QQ 当前行为与四个精准 RED；UIKit 独立弱引用测试失败见本节顶部，不能把 QQ 通过当整组通过。

产品剩余保持明确：QQ 仅 QMusic/ImageCache，重叠 owner 会阻止清理和限写；百度仅普通图片，网盘主体事务未实现。Gurd 当前 41.4.0 的保留判定、删除、完成关联事务未证，源码仍保留旧身份及 scopeUnproven；Swiftgram 缺活账号桥接与索引/文件事务；京东既往被拒路线继续停止。普通图片就绪提示、报告判读和官方 SDK 通过均不代替这些能力。

**2026-12-08 验证续行状态（覆盖下文旧的未上传表述）。** 首次上传后，用户在追加验证确认中明确要求“找方法，继续进行”，随后持续要求完成，因此同一 `codex/apple-native-validation-20261207` 分支已继续修复和验证；授权仍不含 main 合并、发布或手机安装。当前远端 `5d1bd65/#258` 的 Linux 回归证明终态后仍有 S 状态活后代，Apple 未执行。当前候选集中修复两种入口的共享监督：保留独立组 owner，内层 timeout 留在同组，根在真实终态前回收全组；保留实际命令退出码、限定期限与未知状态失败。同步修复 Bash 3.2 变量兼容、前台组取消、旧 PID 归属以及轮询重复查询开销。Windows 当前完整动态 148 项（268.701 秒）和 Shell 94 项（598.824 秒）均在原 300/660 秒预算内通过，零跳过；当前代码同 SHA Linux/Apple 尚待上传后验证。此为采集工具与开发验证修复，不新增五主体生产适配结论。最终以候选项目 memory 和同 SHA Actions 结果记录后续终态，未通过前不交付手机包。

**2026-12-07 一次验证上传授权。** 用户明确同意“允许一次仅验证上传，不发布”：当前候选集中整理、复核后，一次性提交到独立 `codex/` 验证分支，运行现有 `workflow_dispatch` 的 `native_only=true`。这只调整开发侧 Apple 验证的上传先后，不代表五主体已完成，不合并 main、不创建 Release、不让手机安装。先核本轮相关文件和依赖闭包，排除本地进度、原始采集、BK/tmp/memory 及无关改动；测试必须绑定实际上传 SHA。UIKit、图片框架矩阵、Theos、deb 和集中手机验收仍按完整功能包交付流程执行。若这一次云验证失败，先完整定位和集中本地修复，后续上传不视为本次一次授权的自动延伸。

**上传前集中复核。** 本次验证分支为 `codex/apple-native-validation-20261207`，以当前远端 main `b25062830c198b3504a5da1a771107f1abddd411` 为基线。163 条相关文件清单已核依赖和摘要，排除 AGENTS.md 本地规则改动及 `.codexpotter/`；四个带摘要的 JSON 夹具须保持原字节。网络验证组包 7 项、阶段报告 13 项通过，原生编排 24 项中的 Zig 跳过项已用现有编译器另行补验。整组生产复核发现 preparing→started 通知断管会令后台报告中断：候选已提前设置管道保护，报告落盘后仅将 EPIPE 视为终端离开，关闭通知 FD 并继续采集；其他写通知错误、初始无准备握手失败和报告落盘失败保留失败语义。新增双管道屏障回归绑定到同一次 Apple 原生验证，交叉语法不冒充其行为通过。

本节是当前执行入口；后文按日期保存历史证据，不重跑已完成的读取、不执行旧 pending 指令。总目标仍为可信计量、真实清存量、真实限写、关闭恢复、必要数据与性能保持、安装升级增量兼容，五主体未完成不能以几个 SDK 成功结案。2026-12-07 已执行 QQ 有限技术读取、QMusic 子域生产候选实现及独立审查；未提交推送，Apple/宿主行为与整组交付仍未完成。

**当前成果与缺口。** A1—A4 已由 #270 同 SHA 原生与构建证据更新；A5 仅剩当前 UIKit 弱引用失败及修改后的同 SHA 复验。Gurd 41.4.0/414023、AwemeCore UUID `d26448fc2c5030919f29c0aa7f8b217b` 已保存 42 方法/6,192B，加两批 32+8 精确入口/996B，reader/消费者成功，9 个唯一导入已解析。628B 函数存在对象同步，但槽 `0x3cc8eec8` 与清理/白名单的 `0x3cc8ede0` 是否同一保护域未知；96B 是 CFString 结构，不再沿它无限追字符串或把同步解释成清理锁。QQ 已由当前根构造、双实际 writer、队列初始化和 native clear 形成仅 `Caches/QMusic/ImageCache` 的生产候选；正常单 key 分支及四项并发/生命周期/参数问题已修并独立复审，Apple fixture 已由 #270 通过；仍缺自然活 owner、非空清理/限写/同 owner 关闭恢复及性能实测，不能外推 QQ 全部图片。百度普通图片已有旧包同版宿主非空清理阳性，当前候选限写/恢复仍待验。B3 五主体生产适配、当前修改后的完整云验证和集中真机验收均未完成。

**2026-12-07 历史下一步与停止条件（已执行部分以上方 #270 为准）。** QQ 来源拒绝归因已修复并经定向复核，无新增 Critical/Important；本轮十九文件生产/测试差异已单独封存。其后的单文件测试增强将五个拒绝场景改为真实 contextProvider → refreshWithCompletion → published receipt，移除手设 state/reason；定向复审通过，Apple 实际执行仍待云端。按上述一次授权整理整组候选后运行 Apple 原生测试，不发 QQ 局部包。QQ 不重采已取得正文；百度普通图片不重复造适配器。Gurd 仍缺可关联保留判定、删除和完成的宿主事务，未来取得依据时必须同时接入 Source 和 Cache 的生产证明；Swiftgram 仍缺当前活账号桥接与索引/文件事务；百度主体仍缺完整引用及淘汰入口；京东此前被拒路线继续停止。没有新的可执行条件就报告阻塞，不以追加采集或重复测试代替实现。

### 1. 先产出能直接决定代码的契约卡，再执行一次有目标的验证

**文件：** 原位更新 [五主体适配契约与实施边界](../../2026-12-01-五主体适配契约与实施边界.md)，复用其既有固定来源；Gurd 操作设计续写 [运行时验证决策](2026-12-07-gurd-runtime-decision.md)。不另建契约注册表，不再扫安装库存，不要求用户找目录或重交已有报告。

- [ ] 先并行核对 Gurd/QQ 当前匹配实现与现有公开源码契约、Swiftgram/百度固定源码及既存证据。每个引用记录固定源码链接/提交、接口语义、宿主版本差异及可复用范围；公开同名 SDK 不能代替宿主匹配证明。首个交付物是下表五张判定卡，不是新采集器或测试包。
- [ ] 每张卡必须在执行前写完：**一个问题 → 当前来源 → 有限目标/字段与动作 → 正/负/未触发三分支 → 对应生产代码决策 → 硬停止条件**。没有能改变代码决定的结果，不执行该项采集。现有资料足够的能力直接转步骤 2；清理与限写分别判定，writer 未知不阻止已具依据的清理。

| 主体与本次问题 | 取得什么就实施什么 | 明确停止条件与仍缺能力 |
|---|---|---|
| **Gurd 41.4.0/414023，优先。** 宿主原生 clear 是否在必要保留判定有效的事务中处理已确认 ordinary scope；何时才可计量清理结果？ | 将当前匹配身份、活 owner/root、保留与删除时约束、提交/完成语义接入 `AxsCacheKeeperGurdSource.m` 的 `prepareWithContext:reason:`、`validateBinding:context:`、`submitBinding:context:authorization:reason:`；通过现 `AxsCacheKeeperGurdCache.m` 记录同范围非空前后。现协议 BOOL 只表示 void selector 返回，不假造完成回调。清理契约成立就先实现清理；writer/限写/恢复继续单列。 | 仅锁槽相等、metadata 或旧 41.2 契约均不解锁。保留/删除边界、当前身份或完成证据缺一，当前清理保持 `scopeUnproven`。静态 40 入口已完成，不继续沿未知调用闭包递归。 |
| **QQ 9.3.90/9.3.90.610，优先。** 当前普通图片 owner/root 与 host queue 是否可复用；同步、异步 writer 与 clear 的边界各是什么？ | 在 `AxsCacheKeeperImageCacheRuntime.m`/`AxsCacheKeeperImageCache.m` 现发现、owner 登记、写入和清理路径接入已证普通子域；确认清理契约后先交清存量。只有两个 writer 的原参数、回调/错误、队列及关闭语义分别确认后才开放限写。 | root 仍不能与聊天文稿/必要附件区分，或只有 selector 而无活 owner/ABI 时，停止该能力。未触发异步 writer 不算通过，也不扩为全 QQ 目录删除。 |
| **Swiftgram 13.0/319，并行。** 固定源码的账号存储管理怎样从当前活账号桥接到插件？ | 先核实实际匹配的 Swift ABI/可调用入口、活 owner 生命周期、资源引用索引与事务、取消排队删除及保留语义；成立后在现策略/操作回执链增加宿主原生事务适配。实现前在契约卡锁定新文件和接口，不预造 Objective-C selector 或套通用图片 owner。 | 只有源码而没有可调用桥接时，生产主体保持未适配。已提交的 host 删除不宣称可回滚；取消必须分“未入队/已排队/已提交”。 |
| **百度 13.37.5/13.37.5.10，并行。** 已有普通图片子域能覆盖哪些清理/限写，主体资源是否有受支持淘汰事务？ | `AxsCacheKeeperImageLegacySource.h` 与图片引擎已有版本绑定只用于其普通图片能力，继续真实 SDK/宿主回归；主体另核 DAO/索引、完整引用、离线/上传/唯一副本及可重取条件，事务成立才增加主体执行器。 | LegacySource/局部 DAO 不外推到主体；扩展名不证明 File Provider，缺 extension point/domain/item 不接该 API。无完整保留和淘汰事务就保留主体缺口，不裸删数据库/WAL。 |
| **京东 171265/16.2.0，外部阻塞。** 当前只有身份；旧 171240/16.1.90 正文/偏移不适用。 | 仅在独立、明确允许且能证明当前接口契约的证据条件具备后再定义实现；届时仍需 ordinary/permanent/customPaths、owner/ABI、writer/clear/回调和恢复。 | 正文分析被自动审查以 `Potentially unintended activity` 拒绝；不换工具、路径、通道或重新包装同一任务重试。当前无已确认可允许的完成路线，明确保留 B3 未完成，不许承诺整组已可交付。 |

**第一项实际工作如何落到代码。** 先逐项对照已存当前正文和固定源码，不采新数据：

1. Gurd 现调用链是 `IESGurdKit +enable/+didSetup` → `IESGurdFilePaths +cacheRootDirectoryPath` → `+clearCacheExceptWhitelist:`，并需核对 `IESGurdFileBusinessManager +clearCache:`。生产 Source 仍固定旧 UUID/偏移且 `prepare` 生成 unproven scope；不能只替换版本号。若当前来源已证明实际清理普通域、保留集合与删除时复核语义，就一起实现当前身份绑定、真实 scopeProof 和提交前一致性校验，再验证同范围非空前后；否则只为这些缺口设计一次观察。
2. Gurd 观察设计以宿主自然进入上述当前已核方法为边界，先确认是否存在可观测的保留判定/删除阶段及完成点，再决定是否值得执行。只输出本轮匿名 owner/root/资源引用、候选数/保留数/实际删减数、操作开始/返回/实际完成阶段、保留判定与删除期间发生的代次变化；不输出 channel、路径或内容。至少要能区分“保留判定与删除同一宿主事务且保护样本不变”“期间有并发变更/保留受损”“未触发或无完成点”。仅前后两张快照或同一锁对象不足以判成功；观测不到事务关联就停止该路线，不靠增加读取数量补成证明。主动调用 clear 或 hook 的具体范围、必要数据保护和退出恢复须另在可审核设计里确定，当前不授权执行。
3. QQ 先用 `qq-independent-consumed.json` 的十方法正文与当前身份作入口；已有 `SDImageCache` 的 `+0x10` 根字段、异步 `+0x18` 和初始化 `+0x20` 只是静态线索，不把偏移直接当活对象。目标方法是 `syncStoreImage:forKey:`、`storeKeyWithDataToDisk:`、`storeImage:imageData:forKey:toDisk:` 和 `clearDisk`；先确定其中同步/异步实际落盘路径和 ordinary root 的来源。若需观察，只记录匿名 owner/root/队列关联、非空写入计数、入队/执行/回调时序、清理前后同域量、保留引用变化；同 owner 分别覆盖同步写、异步排队写、clear 竞争及关闭后新写持久化。根用途或消息语义无法确认就停止相应能力，不能只改图片引擎 class mask 接通。

以上观察字段是下一项可审核设计的要求，不是已存在生产者、已运行脚本或已验证能力；设计若无法由当前匹配方法提供这些字段，就报告精确缺口，不部署 metadata-only 替代。清理已具足够契约的主体直接实现，不等所有 writer 补齐。

**Gurd/QQ 行为窗口的进入条件。** 先把当前身份绑定、目标方法/调用阶段、仅需输出的技术字段、观察的自然宿主动作、时限、退出与恢复写成可审核设计；每项字段须回答上表一个问题。Gurd 当前 main UUID pin 尚缺，旧 `gurd_readiness_probe.js` 固定旧版本且含拿锁动作，不复用。比较两槽或枚举类字段不会改变实现决定，不部署约 98.7MB 旧 runtime 资产。attach/hook/主动宿主调用属于有影响的操作，先核对已有授权是否具体覆盖及既往审查拒绝边界；已覆盖的继续，未覆盖且确需才请求具体范围确认，不用历史 pending 字样无限停工。设计无法在允许范围内回答问题就直接记录缺失外部条件，停止该路线；一次窗口未触发也不自动重采、不转无界跟踪。

**本步验收：** 每个主体至少给出“哪一项能力已有可实施依据”或“缺哪一个外部条件”，每个拟执行窗口都能映射到一个确定生产变更和明确否定结果；不能以新增报告字段、已 attach、0B 或方法存在交差。开发侧能继续的其他主体同时推进，JD 仍计入最终剩余项。

### 2. 按同一能力契约集中实现，恢复和状态一起修

**既有生产入口：** Gurd Source/Cache/Runtime；ImageCache/Runtime/Coordinator；`AxsCacheKeeperNetworkCache.m`、`AxsCacheKeeperNetworkPolicyReceipt.h`、`AxsCacheKeeperImageEffectStatus.h`、`AxsCacheKeeperGurdStatus.h`；`tools/diagnose/AxsCacheKeeperStandaloneDiagnostics.m`。沿用现策略和回执作为事实入口，不新增另一套权限/成功状态。

- [ ] 每项适配先补对应有用的失败用例，再实现：当前身份/资源范围；已知可清资源和必要保留；同步/异步提交、失败和取消；对象/账号/进程代次变化；前后台与任务超时；限制中非空写入；关闭后同对象新写入及持久化。缺真实宿主契约时测试只能证明调度/判定，不能宣称该主体适配完成。
- [ ] 清理能力、限写能力、配置意图、实际事件、持久化结果分别表达。沿用 `AxsCacheKeeperImageCache` 的 `refreshWithCompletion:` 立即关闭写门并取消尚未进入 SDK 的工作；`performAfterPendingWork:`/`isCurrentWorkGeneration:` 只用于其已定义的排队及代次语义。Gurd 的生命周期入口继续由 `AxsCacheKeeperGurdCache` 管理。关闭后不等待重启；在途原调用只能报告实际终态，不能假称撤销。
- [ ] 同一修复包内核对 `scopeUnproven`、未支持、未触发、失败、partial、已提交与实际完成的展示；旧对象/旧版本/历史累计回执不冒充本轮成功。当前安装升级时复用 `AxsCacheKeeperInstallation.m` 和现发现入口触发增量兼容检查，未知资源保留并说明缺口。

**对应验证文件：** Gurd 用 `tests/gurd_cache_tests.m`、`tests/gurd_runtime_tests.m`、`tests/gurd_status_tests.m`；图片/普通子域用 `tests/image_legacy_source_tests.m`、`tests/image_coordinator_tests.m`、`tests/ui/ImageCacheIntegrationTests.m`、`tests/ui/ImageCacheLegacyIntegrationTests.m`；系统网络用 `tests/cache_mode_behavior_tests.m`、`tests/network_cache_tests.m`、`tests/network_device_verification_tests.m`；统一失败/报告用 `tests/standalone_output_failure_tests.m`。Swiftgram/百度主体的新执行器须在步骤 1 契约成立后同时确定测试文件，不先创建空 adapter。每个新能力保留真实匹配实现的行为验证与宿主待验项。

### 3. 先完成本地能跑的整组检查，再一次推送做当前 SHA 云验证

- [ ] 对实际改动运行定向回归，再独立复核整组 diff、失败路径、恢复与旧功能。现有 Windows 入口可使用 `python tests/test_network_verification_package.py`、`python tests/test_native_orchestration.py`、`python tests/test_device_collection_phase_report.py`；只有改动对应技术读取时才重跑 `python tests/run_private_shell_tests.py`，不为计划重跑已成功重型测试。检查输出/退出码和 skip；桌面编排不是 Apple 行为证明。
- [ ] **整组可实施生产目标完成、本地可执行回归及独立复核完成 → 精确集成本轮相关文件 → 统一提交推送。** 当前候选混有既存修改，不整目录覆盖、不 `git add .`、不 reset/checkout；`BK/`、`tmp/`、`memory/` 不入库。不为 A5 发一个只有工具/失败基线的验证包。若 JD 等必需目标仍受外部阻塞，先明确整组未完成及条件，不能暗自把目标降级为部分交付。
- [ ] 推送后跟进**同一 SHA 的完整** `.github/workflows/build.yml`：collection→native→uikit，image-sdk-matrix→image-framework，build 内 Theos→verify_deb→工具核验。build 与测试可并行；现 release 已依赖 native/uikit/image-framework/build，全部通过才能发布，**无需为此改工作流**。`native_only=true` 只跑 collection/native，不能代替完整门。Actions 不能 checkout 未提交的本地候选，因此不再要求先通过当前 SHA 云验证才允许提交。
- [ ] 同 SHA Apple 定向验证使用现入口 `python3 tests/run_cache_mode_behavior_tests.py`、`python3 tests/run_gurd_cache_tests.py`、`python3 tests/run_image_legacy_source_tests.py`，整组由 `python3 tests/run_native_tests.py --output tmp/native-results`、图片 SDK 矩阵与 `python3 tests/run_ui_tests.py` 执行；以工作流实际结果为准。失败先集中修复关联问题再复验，不把缺环境/未运行写成 pass。
- [ ] 全部云门成功后下载同 SHA deb/工具，检查包版本、SHA、架构、依赖、签名和成员，提供已成功的 Release/deb 链接，再安排步骤 4。原生、Theos、验包、手机效果四类结果分别汇报。

### 4. 一次部署、集中真机验收，完整目标不缩减

只在成功验包后给具体目标操作单；不承诺工具自动证明所有 APP 私有缓存。开发侧先确认可验目标和普通资源范围，用现一次工具入口产生报告；目标未就绪时不让用户盲操作。

| 场景 | 必须取得的结果 |
|---|---|
| 全安装范围计量及增量安装/升级 | 主容器、共享容器、组件计量不重复；当前值/历史值/权限失败/未知区分；升级失配不沿用旧适配。 |
| 清理存量 | 先产生**非空**已确认普通缓存，触发真实清理；同范围前后与实际操作对应，必要保留未变；void 返回或 0B 不能代替。 |
| 限写 | 同类非空动作触发各已覆盖同步/异步 writer；观察真实未持久写入，未触发/失败/partial 分开；清理成功不代替限写。 |
| 关闭恢复 | 限制→关闭只切后台设置，保留同 APP 进程和同对象；同对象新写入真正持久化。进程/对象变化则该项未证，不能用新对象代替。 |
| 保护与生命周期 | 登录、草稿、上传/离线及索引保持；前后台、取消、超时、owner/账号变化、进程重启分别有预期结果；真实卡顿和崩溃不吞掉。 |

一次导出报告与简短体验结果。缺证据先分析这一份报告及已存原件，只有明确新的问题/代码决定/停止条件才安排下一次窄观察。当前手机验证不能代替 iOS 17 环境或卸载恢复安排；这两项保留各自外部条件。

**完成判据与真实卡点。** QQ 本轮已从契约进入实际生产候选，当前继续项是拒绝归因、Apple 行为、宿主效果和性能验证；不得按历史步骤重复取证。Gurd 当前事务、Swiftgram 活桥接/索引、百度主体淘汰事务、JD 被拒路线仍是 B3 的具体缺口。A5/C 必须在整组提交后跑同 SHA 云验证；D 在成功验包后集中验证。任一必需主体仍无合法可执行证据路线，最终目标就仍未完成，不能用百分比、重采次数或工具全绿替代。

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
**候选新增：** `tools/verify/{Makefile,main.m,AxsCacheKeeperNetworkVerification.h,AxsCacheKeeperNetworkVerification.m}`、`tests/network_device_verification_tests.m`、`tests/test_network_verification_package.py`。这些文件已存在于隔离候选中；其源码/本机编排验证不代表 Apple Foundation、iOS 系统 Hook 或目标 APP 注入已验证。

- A1（#270 同 SHA 原生行为通过）：自有夹具 producer/verifier、path/url 初始化、限制持久化、关闭读回、阳性和超时失败已在 macOS 实际运行。iOS 系统 Hook 的手机执行仍待集中验收。
- A2（#270 同 SHA 开发验证通过）：同进程同对象允许→限制→关闭与独立 verifier 已运行；macOS 使用 Hook shim，不能代替手机系统 Hook 和第三方 APP 效果。
- A3（#270 同 SHA 构建验包通过）：产品和独立工具的 arm64/arm64e 构建、版本/源码绑定及依赖检查已执行；iOS 系统 Hook 及目标 APP 注入仍未验证。
- A4（#270 同 SHA 原生行为通过）：单次入口、自测失败终态、报告合并、窗口通知与夹具清理已运行；手机实际调用仍待集中验收。
- 本轮产品改动已修复同一进程再次进入前台时覆盖容量恢复回执的问题。需有此前启用成功和本次关闭成功的记录才能报告恢复。采集器启动失败时会提示交回本轮报告或终端错误。Windows 上已执行生产状态转换回归；真实持久化仍由独立 verifier 和设备行为验收。
- [ ] A5：#270 当前 SHA 的原生、SDK、Theos/deb/工具核验已通过，UIKit 唯一弱引用测试失败使完整 Actions 未通过；按顶部局部修正和精准反例复验后才能闭合。

12 月 2 日在 Windows 复现了 URLCache 同轮限写成功后，重复刷新失败导致关闭时丢失恢复回执的问题。生产状态机现保留本轮曾成功应用限写的事实，并如实报告当前刷新失败。新一轮尚未成功时不会继承上一轮的结果。修前测试在复现断言失败，修后 14 条状态转换断言通过。

工具提示“可以开始操作”后，如果保存观察进度或首次切换到容量统计失败，候选会尝试发布部分完成报告并保留样本、失败阶段和错误码。持续不可写时保留上一份报告。扫描页分别展示用户选择的图片 SDK 策略及宿主已有回执。新增定向用例覆盖单次和持续写入失败，以及无回执、未支持和已有清理回执三种界面状态。故障与界面用例仍待 Apple Foundation 和 UIKit 实跑。

**通过条件：** 开发侧能证明所有正负测试判定可靠，设备工具可验证同对象限制/恢复及跨进程持久化；实际手机运行前仍标设备未验证。图片 SDK 的同对象恢复继续沿用现有真实 SDK 集成用例，宿主内关闭后的行为交由最后一次集中验收，不扩展高频 writer 的磁盘扫描。

已支持图片 SDK 的候选回执会在同一条引擎记录里，按匿名对象编号分别统计非空图片和附加数据的拦截与转交。每个策略阶段最多跟踪四个对象，超出上限或对象无法核实时记录缺口。手机报告保留对应阶段的设置。判断本轮操作时需要对照观察开始前的记录与本轮变化，只有历史回执时只能说明之前发生过。宿主实际持久写盘仍需单独验证。

12 月 2 日已修正图片引擎处理关闭的方式。米家正常关闭时传入空安装指纹和 `notRequested`。此时同一已确认对象保留原安装代次，并记录 `notRevalidated`。首次即关闭、安装检查失败、指纹变化或更换对象时，不能沿用先前对象的写入证据。Windows 已执行生产 C 回归。两份 252.1 报告均缺对象记录，米家在真机上同一对象关闭后写盘仍待验证。

## 工作包 B：五个私有主体逐项转成可实施契约

**现有入口：** `AxsCacheKeeperGurd{Source,Runtime,Cache}.m`、`AxsCacheKeeperImageLegacySource.h`、`AxsCacheKeeperImageCacheRuntime.m`、`AxsCacheKeeperImageCache.m`、现有安装/资源身份及 `scripts/device_collection_batch.py`。不把批次中的 adapter 名称当作已经有执行器。

- [x] B1：已核对现有原件及对应安装身份，并在 `docs/2026-12-01-五主体适配契约与实施边界.md` 固定记录身份、owner/路径/事务证据状态和具体缺口；缺失项保留为未知。
- [x] B2：已交叉核对现有参考仓库方法及格式阴性测试，并按五主体分别记录可证事实和边界；这些离线分析不构成宿主实现或行为验证。

| 主体 | 需要的最小依据 | 有依据后实现什么 | 验收 |
|---|---|---|---|
| Gurd 41.4.0/414023（当前） | 当前匹配实现、真实 owner/root/setup、保留叶/load/lockChannels 与删除时同步 | 调宿主管理事务，在真实可清范围续采；已有 partial 下界保持 | 连续两次非空 op submitted，before/after complete，保留项不变；完整 writer 限制另验 |
| QQ 9.3.90 / 9.3.90.610 | 同版普通缓存根、owner/queue、同步及异步 writer/clear 语义 | 普通图片独立适配，聊天文稿与必要附件保留 | 两 writer 非空限写、清理、关闭恢复和失败回调 |
| 京东 171265/16.2.0（当前仅安装身份） | 当前镜像的共享 owner/getter、writer/clear/path/callback 正文及 normal/permanent/customPaths 边界；171240/16.1.90 的 JDImageCache 与方法记录仅属旧取证，不继承旧偏移 | 旧式单 owner 普通缓存管理，永久/只读保留 | 普通资源非空前后、并发/回调、保留根不变 |
| Swiftgram 13.0/319 | 已核官方同版本标签和账号内置清理实现。仍需插件在对应宿主生命周期内可调用的管理入口、调用 ABI 及完成/保留语义 | 通过宿主原生存储事务桥接 | 清理与索引一致、活消费者/保留资源不损、取消安全 |
| 百度 13.37.5 | 宿主支持的可淘汰事务、离线/上传/唯一副本/完整引用与重取规则 | 只接宿主可恢复资源管理；不裸删数据库/WAL | 非空回收、引用一致、离线/上传/登录保持；没有事务则保持未完成 |

- [ ] B3：每项契约满足后先编写有用的失败用例：身份升级、未知保留集合、owner 失效、并发写/删、取消/重复回调、关闭恢复；随后实现，再用匹配代码/夹具验证。只通过假对象测试不能标真实宿主已验证。
- [x] B4（开发候选）：有限技术读取与消费器已实现。2026-12-02 已按两份封存说明重放 12 月 1 日的现有设备回执，详见 `2026-12-02-五主体已存回执复核.json`。Gurd 已取得当前框架身份，QQ 已确认新版身份，京东旧 171240/16.1.90 的共享类与方法名仅构成局部观察。12 月 3 日 `result-zYLSmdRw/installation.tsv` 确认当前安装为 171265/16.2.0，但该次没有 receipt.bin，不能补齐当前方法正文。两个旧批次均未请求 Swiftgram、百度。后续实施逐项以已证范围和宿主接口为准。

独立工具在压缩报告时保留最近两轮 Gurd 操作及其前后样本。开发侧比较采集前后的已保存回执，要求生产者、安装版本、事件序号和采样范围可以对应。该判读支持已有的抖音 41.2.0/412021 契约，不能放行 41.3.0/413036。两份 252.1 报告都保留了旧插件 238.1 的第 37 轮，原因是宿主版本不匹配，未开始扫描。报告的发布时间也不能代替宿主实际执行时间。两条开发侧命令和适用范围见 [工具判读说明](../../../tools/diagnose/BUILD.md)。

**可交付结果：** 每项要么实现并列明验证范围，要么给出精确缺失字段、可接受来源和受阻的具体能力；后者保持未完成，不能以“已找到路径”结案。三仓库不是五 APP 缓存适配代码库，不能预先保证所有主体可安全实现。

## 工作包 C：整组验证与发布

- [ ] 审查此次 diff 与混合主工作区，只纳入实际整组变更；修改前按根 BK 备份，临时产物在 tmp，必要源/测试/方案入 Git。
- [ ] 本地运行可执行的 Python 编排/包检查。macOS 执行 `python3 tests/run_cache_mode_behavior_tests.py`、`python3 tests/run_standalone_diagnostics_tests.py`、受影响私有/图片套件；新增定向测试必须有精确 RED/GREEN。Windows UNAVAILABLE 不算通过。
- [ ] 整组实现和可执行测试完成后统一 commit/push；跟进同一 SHA 的 `python3 tests/run_native_tests.py --output tmp/native-results`、图片 SDK 矩阵、`python3 tests/run_ui_tests.py`、Theos 和新工具构建。
- [ ] 下载核验 deb/工具的版本、SHA、架构、签名依赖、成员和 Release 元数据。完整成功后才给用户包与一张具体操作单；CI 失败由开发侧修，不让用户替开发试错。

## 工作包 D：用户最后集中操作（现在不用做）

候选手机工具已将目标判断接入一次启动入口。在已核对的米家 11.10.201（构建 11.10.201.367）上，上次关闭或只有旧回执时可开始普通观察。观察期间工具复核当前配置、宿主与图片 SDK 回执及进程线索，分别记录开始时、途中与结束时的就绪情况。米家图片测试仅覆盖已支持的 SDK，五个私有主体继续等待各自的适配。当前候选的 Apple 行为和真机验收仍待执行。

1. 收到经过 C 验包的工作包后安装，启动工具一次；工具先自动做其自有夹具测试和当前就绪检查。先报告哪些目标可验，未实现/未就绪的目标不要求用户去操作。
2. 选此前有稳定阳性写入的米家验证剩余关闭恢复。开始前完成新插件加载，正式限制→关闭阶段只切后台回设置，保留 APP 进程，不从多任务划掉、不重启、不重新安装；系统自行更换实例则记录缺口，不连续重试。
3. 顺序：只清理模式产生非空缓存→按正常后台行为触发清理→限制并清理后做同类非空动作→关闭该 APP 开关后回原 APP 做同类动作。此轮专测缺口，不要求每个 APP 四模式各跑十分钟；自动模式已有本次正向证据。
4. 本轮真正新增并就绪的私有适配逐个做指定动作，动作由完成实现后的操作单提供。正常查看登录状态、既有草稿/上传/离线内容是否完好即可，不上传这些内容。工具汇总回执，不能自动替用户确认全部业务数据。
5. 一次导出单份报告及简短体验结果，仍放 `packages/采集报告`。工具若明确失败或长时间无进度，开发侧使用已有报告定位，不先要求再开一轮。iOS17/卸载恢复另需对应环境与明确卸载安排，目前保持外部条件。

**当前交付顺序（2026-12-02）**　开发侧沿用两份已存设备回执和五主体契约顶部的当前表。优先核实各宿主支持的可调用管理接口，并落实上表的普通缓存和保留范围。当前五项自动适配都缺实施所需的宿主事实。按整组完成后再推送的约定，随后在同一提交上运行 Apple Foundation、完整 Actions、Theos 编译及验包，通过后发一次手机验收操作单。现在无需用户操作手机。

## 2026-12-06 后续方案：从 Gurd/QQ 新回执推进到可实施范围

### 已证明与未证明

新设备结果为 packages/采集报告/result-SBWOFAhU/，对应 Gurd 41.4.0/414023、AwemeCore UUID d26448fc2c5030919f29c0aa7f8b217b；QQ 9.3.90/9.3.90.610、主镜像 UUID ca91d4babe6b36998e9a5d309c7d80a7。原始回执完整保留。

Gurd 最终消费 gurd-after-consumed.json 证明固定 catalog 的 42 个 own-method 正文、6,192B 和函数边界已通过字节复核；gaps=[] 只表示这 42 个目标函数体没有缺片，不代表调用闭包。instruction-coverage-summary.json 显示反汇编有 1,548 条指令、512 个外部控制转移和 101 个直接目标未在原始导出中。clearCacheExceptWhitelist: 有 144B 正文，但保留 predicate/叶 getter/setter 与 writer 的一致性链仍未闭合；旧 41.2 的事务事实不能继承给 41.4。当前 scopeUnproven/productionPredicateV1 门应保持关闭，不能改版本、伪造 proof 或将通用快照升级成删除时保留证明。

QQ 的 qq-independent-consumed.json 是对旧 partial 的精确补读：十个固定 own-method 正文和 2,080B，通过原 installation/receipt/recipe 绑定及元数据前后摘要核对。补读 JSON 本身不含完整 header、函数表或可重放的全镜像字节范围；另用同身份旧基线 receipt 的完整函数起点表做了离线边界审计：520 条已解码指令中有 129 条方法外直接转移边，涉及 38 个唯一目标，全部命中精确函数起点；另有 18 条方法内分支边。旧账本中的 11 个“未解析目标”是四个已保存方法内的局部代码块目的地。38 个入口相邻起点推算的声明函数长度合计 304B，目标函数正文并未保留；这不是递归调用图。owner→普通根→串行队列、全部磁盘写入终点、clear 与 writer 的竞争、聊天文稿/附件保留及关闭恢复仍未知。

两个主体当前 runtimeABIValidated=false、contractValidated=false。静态正文完整不是可调用 ABI、清理事务或写入效果。已有 252.1 同实例 URLCache/SDWebImage 测试、米家/彩云回执、Swiftgram 13.0/319 公开源码只适用于各自注明范围，不能外推成五个私有主体已经适配。

### 设备与包门状态（2026-12-07）

`result-SBWOFAhU` 已关闭 2026-12-06 Shell Resume 工具对 Gurd/QQ 限定技术读取的设备执行门：报告记录的目标/profile 与续读包 SCOPE 对应，续读 receipt 与 `result-MyVcKYYB` 的 QQ 基线 receipt、安装摘要吻合，Gurd/QQ 目标及整体退出码均为 0。此为间接包绑定；报告未保存外层 ZIP SHA 或唯一 run ID。较早的 `result-MyVcKYYB` 属三主体批次，整体退出码为 1（Gurd/QQ 未通过，JD 技术执行退出 0）；不得把它写成 JD 正文已审或三主体成功。以上只关闭工具包的设备技术采集门，不关闭 CacheKeeper 插件候选的同 SHA Apple/Actions/Theos/deb 构建验收门，也不证明任何清理、限写、关闭恢复或必要数据保留行为。

原生 reader 启动自检另有已保存结果：`result-vbRtVN8B` 的 startup 监督退出码为 137；`result-1rbCaVXU` 的 startup 退出码为 138、外层退出码为 1。两份 stdout/stderr 为空。本地未发现时间与该 reader/timeout 匹配的 `.ips` 或 `.crash`；现有百度网盘诊断与其无关。无需重跑 `run.sh`；若仍需判定这两次启动的故障线程和退出根因，只能依赖与原运行对应的既有系统诊断记录（若有），不能从退出码猜因。

### 下一步工作包

**E：保存字节的直接边缘账本与有界补读可行性。** 从两份已封存方法指令和消费结果，逐条记录来源 owner/selector/ABI/正文 SHA、直接 b/bl 目标、目标是否落入原回执保留字节范围、原始 UUID/header/receipt SHA。间接导入、寄存器目标、调用接收者、对象状态、ownership、队列及必要数据标成 unknown。目标落在某个保留范围只表示字节范围相交，不证明它是函数起点、可调用 IMP 或目标符号。

E 阶段当前回读：修订前账本缺少 targetFileOffset，故旧统计先视为未复核。当前消费者从封存原件重生成到候选 tmp/ledger-refresh-20261206/：Gurd 538 条直接转移中 26 条映射到已保留字节、512 条未保留；QQ 144 条均 notCompared，因为续读报告无完整 file layout/ranges。QQ retainedDirectTargetCount=0 不代表无相交。两份新账本保留 receipt SHA/UUID/header 绑定，runtime/contract 均 false。

Gurd 用原始 receipt 中完整的 6,876,968B 函数起点表核对相关直接文本目标：40/40 是有 next start 的精确入口，函数体共 996B、最大 628B，现有 8 KiB/函数、64 KiB 总量均可容纳；32 个函数动作上限要求分成 [32,8] 两批。另有7个目标位于已采方法正文内部，不得另读成独立函数。隔离候选恢复了与实际 profile digest 一致的 sealed profile（SHA `1270b0b901bf0570ceb82ba7af3065a52fa106b2233a0926a2dbbc4203aa7e14`），从而用现有 parser 对真实 Gurd receipt 再消费，42方法/零缺口；不是跳过 digest gate。`gurd-related-targets.json` 绑定当前 receipt SHA `09253b770f639de8d7bb9d4f8ac809b42a1b105f81a2caf8e725d963ef2763cf` 与 functionStarts SHA `28656de391b972d89e3a3a905707e7eaf4d6ae4a5c5a3ece14478c059e12cb1e`，列出完整40个精确范围、两批 `[32,8]` 及7个正文内部目标。它只证明预算范围可读，不证明目标 owner/ABI，也不证明保留事务或清理正确，所以不据此放开产品门或生成手机包。

QQ 补读已按摘要绑定旧 receipt、安装摘要、版本/build 和头部摘要；桌面真实 consume_resume 与封存的 10 方法补读逐字一致，且已有 `result-SBWOFAhU` 记录限定续读入口成功。旧函数表审计的 49 个目标中，38 个有精确起点和后继边界；304B 是相邻起点推算的声明函数长度总和，目标正文未保留；另 11 个目标是方法内代码块，不是入口。另有独立已保存正文边审计：129 条方法外直接边指向上述 38 个精确入口，18 条是方法内分支边。只证明离线控制流地址与边界，不表示被调函数语义或清理契约闭合。

旧账本保留在封存报告，不覆盖。当前格式输出位于候选 tmp/ledger-refresh-20261206/。Gurd 重算为 26/538 个目标落在保存字节范围；QQ 当前补读账本为 144 条 notCompared，因为该续读输入不带完整 layout/ranges，不能把该状态解释成未命中。基于同身份旧基线函数表的独立 QQ 审计确认 38 个唯一外部直接目标皆为精确入口；11 个历史 unresolved 目的地是局部分支块。304B 只是 38 个入口的推算函数长度总和，目标函数正文仍未取得。这些结果不证明调用语义、owner/队列/写入覆盖或清理事务；审计脚本重算数据但不自行强制所有输入来源摘要绑定，来源关系另据封存报告字段交叉复核。

- QQ 续读回执保存十段方法正文，但不包含函数起点表及其余正文范围；目标边界仅可从同身份旧基线函数表审计，补读仍需复用固定 recipe，不从方法摘要猜测调用目标。
- QQ 的续读结果只保存十个方法的准确边界/摘要，不含完整 header、function starts 或全量 ranges；不能只凭续读 JSON 重放调用目标。当前 38 个方法外目标的入口判断来自已交叉核对身份与摘要的旧基线函数表，不能移用于其他版本或镜像。
- 固定 recipe 补读复用现有 ranges/functions 动作；每目标≤8 MiB读取、180秒、8 KiB/函数与64 KiB累计不变，版本/UUID/SHA不合即 partial；不新增手机操作。先完成封存字节对应的入口核验和合成 reader/consumer 测试。
- 专项通过只允许声明准确目标正文已取得。若固定读取 schema 不能表达所需目标或预算不足，记录精确差距，不放宽 selector 闭集或预算，不读业务容器，也不把后续包称生产适配。

**F：非 Gurd/QQ 主体依据收敛。** 百度扩展资料只确认扩展注册及容器，不含 NSExtensionPointIdentifier 或 File Provider domain/item 证据；不将扩展容器统计当成可逐出 item。Swiftgram 固定 13.0/319 源码已给宿主管理 API，但插件可调用 Swift ABI/正常活 owner 仍无证明。分别记录已有宿主清理 API、插件可调用桥接、行为结果三层；公开源码或既有安装资料不能闭合时，列出明确输入缺口，不重复读取已覆盖元数据。

**G：整组交付核验。** 本地对 E/F 候选和现有产品方案做独立复核及所有实际可执行回归；Windows 对 Foundation、UIKit、Theos 目标报 UNAVAILABLE 时不算通过。候选完整 workflow 可在同一提交的 GitHub hosted macOS 执行：SDK来源与真实框架测试、全部原生套件、UIKit、Theos/deb、工具包 SHA/架构/依赖/签名与 Release 清单核验。推送前逐项比较混合主工作区与隔离候选，只集成本轮目标相关变更，不覆盖或顺带清理无关改动。G 通过只完成开发交付门，不替代 D 真机真实写入/清理/同对象关闭恢复/必要数据保持验收。

### 百度 File Provider 现存资料核验

既有 tmp/core-remediation/all-app-live-info.json 在 com.baidu.netdisk 下记录多个已注册扩展标识和容器路径，包括 com.baidu.netdisk.files-extension。字段只证明扩展注册/容器枚举，未提供对应 Info.plist extension point、provider domain、item identifier 或可逐出状态。因此目前不能据此接 NSFileProviderManager，也不从名称判断 files-extension 是系统 File Provider。宿主私有下载与 SQLite 资源的存量清理/限写仍未知保留；只复用已有本地资料，不额外读取设备。

### 测试与完成条件

- [x] 离线 ledger 核对 UUID、receipt/body digest、指令连续性和边投影；Gurd 先映射 VM 到 file offset 再比较保留范围，未知目标保持 unknown，runtime/contract 为 false。端到端测试使用不同 VM 与 file offset，并加入原 VM 地址 decoy。
- [ ] Gurd 函数起点筛选与固定 recipe 桌面测试验证 exact start、next boundary、非入口、无后继、缺片、版本/UUID/SHA失配和预算失败；若当前 recipe action 上限或 schema 无法表达所需目标，停止生成手机包并记录限制。
- [x] QQ 旧基线绑定头部、函数表、安装摘要、补读 receipt 与版本/build 已复核；49 个候选目标中 38 个有 exact start/next boundary（304B），11 个不是精确入口。只说明可有界补读，不证明产品契约。
- [x] QQ 旧基线 receipt、header、installation、version/build 与 resume recipe 来源已交叉绑定；本地固定范围续读消费器与封存十方法结果一致，手机 `result-SBWOFAhU` 的 Gurd/QQ 续读入口均为 exit 0。离线边审计得到 129 条外部直接边→38 个精确函数起点、18 条方法内分支、11 个局部块目标；304B 仅为推算函数长度，目标正文未保留。上述不表示 ABI/contract/runtime 已验证。
- [ ] QQ 续读失败矩阵仍需覆盖错 UUID、receipt/header/profile 摘要、方法、表缺片、目标非入口及报告与 recipe 不匹配；完成前不得把来源摘要一致性写成所有对抗性输入均已验证。
- [ ] 每个主体按能力核对宿主管理入口、普通资源范围、必要数据排除及并发/失败语义；清理契约成立即实现清理，writer/关闭恢复另有独立契约与行为验证，不互相冒充或阻塞无关能力。
- [ ] 整组实现、本地实际可执行回归和独立复核完成后统一提交推送；随后验证同一最终 SHA 的 hosted macOS Foundation、Actions 全部 job、SDK/UI、Theos/deb/工具，成功验包后提供一次集中手机操作单。未触发、未知及失败不得报成功；不得要求云验证先于该提交存在。
- [ ] 每个私有主体的实施契约、生产实现及开发侧行为回归按能力逐项闭合后统一提交；真实宿主清理、writer/开关、同对象恢复与必要保留在同 SHA 云门及验包后集中真机验收。静态/夹具不替代宿主效果，证据不足的必需主体保持未完成，不以部分包转交用户试错。

本节方案依 12 月 6 日实际报告与当前源码重新定界；旧历史表里的地址、selector、版本不能直接作为当前输入。原始报告只消费、不覆盖；无需用户重跑已交报告。

**12 月 2 日候选复核。** URLCache 刷新按实例处理容量访问异常。关闭限写时，仍在初始化的非零容量请求会报告待恢复，直至初始化完成并核对结果。图片 SDK 清理前会核对已登记的对象和目录、SDK 文件名格式及普通文件的链接数。目录身份或修改时间在采样后发生变化会取消提交。SDK 抛出异常会保存失败回执并结束该轮。SDK 最终仍按路径执行清理，外部写入者在原调用中的变更无法锁定。文件名也不能独立证明业务归属。

Windows 已实际验证普通文件和硬链接的拒绝判据，并用真实文件系统区分稳定目录、同目录新增文件和整根替换。真实图片 SDK、原生异常及并发场景已加入 Apple 测试矩阵。Gurd 对已知不匹配的宿主会先行退出，避免重复校验安装文件。Swiftgram 13.0（319）的设置页提供手动存储管理指引。百度 File Provider 的公开接口条件见[五主体适配契约](../../2026-12-01-五主体适配契约与实施边界.md)。

开发侧使用 `python scripts/device_collection_phase_report.py --phone-report report.json`，一次读取同一份报告中的米家图片转交和 Gurd 连续两轮回执。已存两份 252.1 报告都不足以确认本轮同对象恢复或两轮新提交。新的源码、测试和文档须经过同 SHA 的云端测试、Theos 编译与包核验，之后才能安排手机实测。

新文件，无旧版本可备份。任务内不逐项提交，按项目整组交付约定覆盖通用技能的频繁 commit 建议。

## 历史记录：2026-12-01 开发候选与旧诊断提交

工作包 A 的生产核心复用夹具、四阶段 CLI、八进程编排、单次启动报告整合、成功自造夹具清理、设备双架构构建配置和合包检查已写入当前候选。`tools/verify/` 只运行自造 URLCache 数据，设备链接已有系统 Hook 库；不改变 APP 配置或为五主体启用未知执行器。启动先显示等待，观察首样本落盘后才提示操作；自测失败仍保留只读报告并明确不能做功能验收。

源码独立审查修复原始 `..` 路径、成功夹具收尾、缺验证器静默跳过以及 CLI 反例身份问题。已执行 Windows 包编排10/10、launcher1通过/2个POSIX跳过、native编排23通过/1缺Node跳过、image编排4/4、精确失败控制6/6、AST与shell语法检查；包测试使用受控外部命令输出，不是iOS构建证明。两个新Apple runner真实返回2/UNAVAILABLE，精准行为RED/GREEN尚未运行。

B1/B2 已有逐主体可追溯字段与输入边界，见 `../../2026-12-01-五主体适配契约与实施边界.md`。Gurd当前版本匹配与保留事务、QQ同步/异步共同保护域、京东正文及普通/永久路径语义、Swiftgram活ABI/引用/索引事务、百度明确可淘汰事务仍缺，B3生产适配与宿主行为验收未完成；B4有限技术取证工具候选已完成离线实现与验证，但尚未在设备执行，执行前仍需针对该具体读取范围取得单独授权。

环境恢复后，已将28文件候选上传到既有 `diagnostic/urlcache-native-1e9c550-20261201`，提交 `ad672ddec9d17234a6f714f741a77f80d923230e`，完成第253轮完整云验证；main仍为b250628，未发布Release。本轮结果：采集相关94项通过；65原生组中64通过，新增verification-session包含精准旧版RED、真实八子进程、失败保留和启动握手；network-device-verification停在缺实现红例链接，后续实际缓存变异行为尚未运行。六SDK中五个版本各41项GREEN及1项精准RED通过，5.18.11在上游SDK编译600秒超时，未执行产品断言；UIKit因原生失败跳过。

Theos插件及双工具构建、云端验包成功；下载后核对GitHub artifact SHA及逐成员字节，独立检查deb18成员、五个二进制十个arm64/arm64e切片、版本/SHA、依赖、CodeDirectory代码页及XML/DER权限绑定均通过。上述仅证明253候选构建和相应测试，不能代替完整行为、手机加载或五主体适配。

集中修复范围：缺实现红例仅对其weak_import符号允许未定义并保持运行时精确NULL断言；SDK测试超时保存已捕获输出并将阶段写为timeout后继续抛错；更新双工具构建说明。没有放宽产品契约、测试预算或共享进程监督。最终修复提交仍须重新跑同SHA完整原生/UIKit/SDK/Theos和产物核验；C/D保持开放，现在不要求用户重复手机操作。

## 2026-12-01：254.1 诊断候选开发验证结论（未发布）

诊断提交 `207b11820140e170f1380e7ba31b52ab0f014db7` 的 Actions `46626410008`（#254）整体成功：11个验证/构建作业成功，Release因诊断分支预期跳过；main保持b250628，没有发布254.1。

新增自有网络验证工具已完成开发侧验收：生产URLCache核心同对象允许→限制→关闭、path/url及request/task、独立新进程读回、缺实现精确RED、两项生产变异RED、失败/身份/路径边界均实际运行；一次入口完成自测、首观察样本落盘握手、失败保留和只读报告。macOS使用Hook shim，iOS只完成双架构构建/签名/依赖核验；当前手机系统Hook执行及第三方APP注入仍未验证。

本次完整证据：65原生组PASS；采集94项PASS；六固定SDK共246正常方法+6精准RED/0skip；UIKit9套27阶段，165实际正常方法+4精准RED；Theos deb与双工具ZIP构建通过。下载产物按GitHub原始artifact摘要、同SHA归属与解包字节核对，五二进制十切片的架构、依赖、版本、代码页及权限绑定通过。耐久证据入口为项目根 `packages/验收证据/0.7.2-254.1/验收结论.md`，归档明确为未发布诊断候选。

旧诊断 SHA `207b11820140e170f1380e7ba31b52ab0f014db7`（Actions #254）的工作包 A 开发源码、测试及合包验证已闭合；该旧 SHA 的 C 诊断分支同 SHA 验证/验包也已闭合。这些结果不代表当前未提交候选的 A5 或 C 已通过；当前候选仍须完成同 SHA Apple/macOS、Actions 与产物核验。正式 main 整组集成与 Release 尚未进行。B3 五主体生产适配与宿主效果验收、B4 仍缺的宿主依据（两份 12 月 1 日设备回执已重放）及 D 手机一次验收均未完成。具体可实施条件与已排除路线见 `docs/2026-12-01-五主体适配契约与实施边界.md` 的最后一节：技术原件/匹配接口不足与既往设备执行审核拒绝是两个独立问题，不互相替代。

将来正式交付后，手机只需解压完整工具并运行一次 `sh run.sh`，等待明确“可以开始操作”；若提示“请勿做功能验收”，停止模式操作并保留报告；出现完成.txt后回传同目录report.json即可。该流程已开发验证，但本轮未发布、不要求用户现在安装候选包或重复采集。

## 历史记录：B4 工具准备期（先于 12 月 1 日两批设备回执）

用户继续实施后，开发侧完成一个可审一次执行候选，而不是要求用户找类名/目录。桌面入口生成固定recipe、SHA清单和一次Bash脚本，消费结果复用本地Mach-O数据格式；没有SSH/上传/设备执行分支。未来执行需对具体产物重新审查与授权，当前不执行旧被拒范围。

候选只定位登记APP安装Bundle及指定镜像：QQ固定身份的owner/root类方法与必要selector/classref/indirect依赖；JD已定18+2方法的真实函数起点边界；Gurd当前版本AwemeCore头身份。符号依赖由同一次程序按indirect/nlist/string顺序自动完成，不让用户多轮复制命令。正文明确为软件技术字节，不是业务数据；加密覆盖、版本/UUID/文件变化、越界与预算耗尽显式partial/failed。Swift/百度不做未知活对象调用或数据库读取。

验收不要求形式证明所有未来writer或宿主ACID：普通图片限写绑定当前身份/ordinary root与已知落盘终点，插件协调可用真实并发/失败/恢复验收；Swift采用宿主best-effort清理语义，实际测量允许partial，提交后不假称撤销。Gurd范围可证前仍不提交。当前最小接口事实尚缺，先用可运行候选补齐，不新增空适配器。

步骤：固定recipe/源码依据 → 自造完整Mach-O精准解析及格式阴性 → 真实Bash一次本地读固定fixture/不泄漏canary/预算身份失败 → 现存QQ稀疏资料精确缺字节 → 整体只读审查 → 给父提供真实命令与产物SHA供窄授权。旧254工具及CI证据不重跑、不另发包。

实现与本地验证已落地：`scripts/private_contract_candidate.py`提供prepare/consume；固定recipe绑定QQ/JD同版header、已知方法入口和必要指针/导入依赖，Gurd仅当前AwemeCore头。完整函数起点表只读取一次并保留技术原始字节，消费端独立重放真实边界；不会再以固定小窗充完整函数。8项控制器/真实Bash集成测试和18项纯字节解析测试通过；真实整链验证getter32B、两个indirect符号、selector，并覆盖错版、截断、加密、真实超时、伪函数边界、字符串夹带、缺退出码、失败原件持久化。独立审查4项问题已修并复验。

这只是B4有限技术取证候选，B3五主体适配仍未完成。QQ classref当前只取8B槽、不伪称dyld绑定；getter/helper及京东block/委托仍以实际采得正文评估，不承诺一次静态表即可闭合完整调用链。QQ现存188范围精确缺两个4B是第一阶段缺口，后续nlist/string、root语义和宿主行为仍需完整验证。候选没有SSH/上传/设备执行分支，未推送、未另发包。

## 2026-12-03：固定 own-method 补证工具已本地验证，五主体适配仍未完成

旧京东回执已固定 `JDImageCache` 和三条 selector，但没有当前共享 owner 的方法表和正文。候选现可在同一次有界读取中沿固定 classref → class/RO → metaclass（类方法）→ own-method 表 → 匹配 ABI/IMP → 真实函数起点后继，自动补齐这三条技术字节；absolute 与 relative-indirect 均已由真实 Bash 到消费器验证。未知 selector 字符串不跟读，不解析继承/category，不扩成任意调用链，静态正文不等于普通根、保留事务或运行时 ABI 已证。

可审包位于项目根 `tmp/jd-own-method-candidate-20261203/CacheKeeper-JD-OwnMethods-20261203.zip`（22221 B，SHA-256 `57e3c4d6fe01df1193847da1459a3255e35358f264c6039aaa0675bf5c9c5be0`）；配套 `prepared/读取范围与运行.md` 写明适用京东 `171240 / 16.1.90`、UUID `94d5982f9c983780ae8266d641808772`、固定三个 selector 和路径。collect.sh SHA-256 为 `7d033f00f29e94f42540835cf8a84766386bb27b0b6cb71fbed0f6d688b951b4`。一个 `sh run.sh` 入口先验 SHA，再保存唯一 `result-*` 内 receipt/stderr/exit-code，不需要用户处理标准输出；未混装旧 SHA 的 ckdiagnose。

本次上限仍为 APP 镜像读取 8 MiB、180 秒加 2 秒终止宽限；完整函数表只读一次，每正文最多 8192 B，最多三条；所有输出范围总计最多 4096。元数据缓存只复用已输出技术范围，跨缺片字符串不重复累加；解码方法表只处理当前 12/24 B 方法项，避免逐项复制整表。达到范围上限会保留已有回执并显式失败，消费器仍返回 partial。

实际验证：parser/既有控制器45项通过；新增7个真实Bash场景通过，修后双编码和未知owner3场景冻结复验通过；元数据5项、一次入口7项通过；4096条有效回执纯Python消费保留通过。固定包语法、SHA256SUMS和已有原件本地回放通过，回放仍报告最先缺失的meta40 B及method-list header8 B，未伪造为新设备证据。新测试已接入原Actions采集作业，尚未云端运行。

本轮无SSH、手机执行、提交或推送。B3五主体执行器、A5/C当前候选同SHA Apple Foundation/完整Actions/Theos/deb、D集中真机验收保持未完成；旧207b118/#254不能替代。新手机读取只能按上述具体包范围审查，旧封存队列不重跑。Gurd当前保留与完成事务、QQ当前版owner/root与writer/clear、Swiftgram活账号桥接/ABI、百度主体淘汰事务仍需各自最小宿主依据。

2026-12-03 候选已另归档到项目根 `packages/诊断工具/2026-12-03-jd-own-methods/`，ZIP及prepared七文件与tmp产物逐字一致（ZIP SHA仍为57e3c4d6fe01df1193847da1459a3255e35358f264c6039aaa0675bf5c9c5be0）。正式引用归档路径；packages继续忽略，不随源码提交。

### 2026-12-03：手机启动回执与同范围 r2 修正

真实回执 `packages/采集报告/result-sDfZL9ev` 的退出码为 1、receipt 为空；stderr 显示四个核心文件校验成功，但中文说明文件精确路径不存在，collector 未执行，不能据此确认当前手机宿主身份或方法正文。旧 ZIP 的七个成员、UTF-8 文件名标志、CRC、manifest 和摘要全部一致，手机端具体缺失原因未知，不归因用户或解压器。

修正限定在启动/打包链：SHA256SUMS 固定包含 recipe.json、collect.sh、run.sh 三个运行依赖，入口拒绝缺项、重复、额外路径及摘要不符；README 与 ASCII SCOPE.md 只供阅读，仍列在完整归档 manifest。prepare 统一生成说明、清单和 ZIP，不再额外手改正式包。正式修正版 `packages/诊断工具/2026-12-03-jd-own-methods-r2/CacheKeeper-JD-OwnMethods-20261203-r2.zip` 为 22694 B，SHA256 `752e8a7b70b4d93a305761744a47f9dd60edcce35f3575b6a79a6bbd035d28a7`。collect SHA `7d033f00f29e94f42540835cf8a84766386bb27b0b6cb71fbed0f6d688b951b4`、recipe 文件 SHA `9383dfb20aee42caf718eef752c1ff0c0c86751c1406027635c159a2efe9d5cd` 与旧包逐字相同，读取范围和预算未变。

实际验证：两个新增用例先出现五个预期失败；修后启动器 11 项（7.569 秒）与 parser/candidate 45 项（97.828 秒）全部 exit 0。测试实际执行 ZIP→unzip→Shell，覆盖说明缺失/改名、核心缺件/改动、异常校验清单。正式 ZIP 另行解压，用本机 registration 拒绝替身执行原封 collector，确认到达 reader 后 registration-failed、无镜像读取、消费者 partial；这不是手机验收。独立审查未见阻断项。证明见 `tmp/jd-own-method-launcher-r2-20261203/official-package-verification.json`，RED/GREEN 回归日志在候选 tmp。原始手机三文件保持不变。

下一步只需把 r2 ZIP 在手机解压到新的独立目录，在 CacheKeeper-PrivateTechnical 内执行一次 `sh run.sh`，回传同级 result-* 全目录（三文件）；不编辑校验清单、不替换单个入口、无需启动京东或操作插件。开发侧消费真实结果后继续正文分析。五主体、当前 SHA Apple Foundation/Actions/Theos/deb 和集中真机验收仍未闭合；本轮没有设备动作、commit 或 push。


## 2026-12-03：京东当前安装镜像动态定位工具（本地验证完成，设备未运行）

当前手机京东已为 171265，旧 171240 固定配方返回 identity-mismatch，不能只替换版本号继续使用旧地址。本次独立 C 工具从当前镜像的 classlist 自动定位唯一 JDImageCache，再读取固定三条 own method、静态 ABI/IMP 和真实函数后继；版本只记录，当前技术正文仍必须由新回执证明。绝不把本地合成镜像当手机原件。

正式本地包：`packages/诊断工具/2026-12-03-jd-dynamic/CacheKeeper-JD-Dynamic-20261203.zip`，14,576 B，SHA-256 `583fe027fc422f2f3e581956e2f4f01ba1bd05e37c9c49d8a2f6d0f27557b5dc`（路径相对项目根）。不启动 APP、不附加进程、不读缓存内容、不清理。预算仍为实际读取 8 MiB、180 秒、固定三方法各 8192 B；为扫描完整类表，读取次数上限明确由旧 4096 扩至 100000，每笔实际读取独立计费与保存。arm64e、chained fixups、必要范围加密均明确失败。

手机执行前提：已安装 RootHide 越狱终端；先用 `jbroot /Library` 显示文件管理器可见的准确路径，在其下新建 `CacheKeeper-JD-Dynamic-20261203`，将 ZIP 的五文件放在这一层。随后在同一终端运行 `cd /Library/CacheKeeper-JD-Dynamic-20261203 && bash run.sh`。工具只修改自身可执行位并创建本目录 result-*；用户交回整个结果目录，成功或失败都不用等待完成.txt。原生签名仅含 platform-application、no-sandbox、AppBundles，不含 AppDataContainers。不能从 RootHide /var 或 /tmp 直接加载；旧工具 SIGBUS 原因未证，本次不声称已修复手机启动。

当前代码最终统一运行 `python -B -m unittest discover -s tests -p 'test_private_dynamic_*.py' -v`，42/42、49.358 秒、exit 0（launcher 10、native 15、consumer 17）；旧 candidate 20 项、共享 parser 25 项分别通过。27547 类目标末尾的合成镜像真实 native 执行读取 82662 次、3666170 B、0.899 秒，三个方法齐全；这是 Windows 合成输入验证。iOS 交叉编译使用正式 SDK 16.5、严格警告，exit 0；14 项架构/来源/代码页及权限核验均通过，Mach-O SDK 字段由 Zig 记录为 16.0。ZIP 五成员与源码/签名产物逐字回读通过；耐久证据保存在包旁 verification/。

消费命令：`python scripts/private_dynamic_receipt.py <整个result目录> --output <新JSON>`，只采用最终 wrapper exit-code.txt，独立复核全部来源读取与安装前后稳定性。阶段失败/超限/缺片一律 partial，runtimeABIValidated 与 contractValidated 保持 false。下一步取得这一次新回执后直接分析三个正文，决定共享 owner、普通/永久根和实际 writer 的具体生产实现；不重跑旧 r2、不重复全机扫描。Gurd、QQ、京东、百度主体、Swiftgram 的生产契约/真实效果、当前整组 SHA 的 Apple Foundation/Actions/Theos/deb 和集中真机验收仍未闭合。本轮没有 SSH、手机操作、提交或推送；新增动态用例尚待整组云端入口接入及运行。


### 2026-12-03 r3：真实手机失败定位与 Windows 组包换行修复

`result-y6wYb4ZF` 只有 exit-code=1、`failure payload-verification` 与空 stderr，没有进入安装查询或启动原生工具。原 r2 ZIP 的 SHA256SUMS 是 Windows CRLF，严格启动器逐行校验因此拒绝；旧测试手写 LF 清单，遗漏了真实组包出口。已用原 ZIP 真实 `sh run.sh` 复现，唯一改清单换行即通过两文件摘要并到达受控登记查询终点。

打包器三个文本出口现明确 LF，运行脚本与原生二进制逐字不变，完整性检查保留。新增真实 prepare→ZIP→解压→sh 入口阳性与篡改阴性；修前精准 RED，修后 launcher 12/12（43.418 秒、exit0），独立两条新增测试通过。最终 r3 ZIP 又以原字节执行 sh 入口，两核心校验均 OK 后受控停止；这是桌面包校验证据，不是 iOS 已运行。

当前包 `packages/诊断工具/2026-12-03-jd-dynamic/CacheKeeper-JD-Dynamic-20261203-r3.zip`，14,937 B，SHA256 `50486c53046fd8500a620f7f516c7c2abade6d806842dce879b5410dfc1ed284`。用户只需把同名展开目录中的 SHA256SUMS 放到手机原工具目录、替换旧同名文件，再按原方式执行 run.sh；保留既有 result，不换目录、不要求电脑终端或 SSH。新结果用于继续真实代码分析，五主体产品及整组云端/真机门不变。


## 2026-12-06：Gurd/QQ 新回执消费与当前边界

本次已消费 `packages/采集报告/result-SBWOFAhU`，原件不改写。Gurd 安装为抖音 `41.4.0 / 414023`，AwemeCore UUID `d26448fc2c5030919f29c0aa7f8b217b`；完整回执中实际 chained pointer 格式为 6。桌面消费器修复元类自身 RO 解析错误及重复排序后，42 个 own method、6,192B 正文通过独立字节/边界核验，gaps 为空，真实回放 6.60 秒。QQ `9.3.90 / 9.3.90.610` 的本次补读与原基线、封存 recipe 绑定一致，10 个方法共 2,080B 通过；旧基线仍保持 partial/invalid-function-starts。

这是技术读取闭合，不是生产契约或运行行为通过。Gurd 属性 getter/setter 中存在单条 B 跳板，目标正文不在本次导出范围；仍缺当前版本保留叶、相关 writer、候选与删除时检查共享的一致性边界。QQ 虽已取得当前 init、clearDisk、同步及异步 store 方法边界内正文，外部调用、初始化选择器、owner 到队列和普通根归属、全部 writer 与清理/关闭恢复的契约仍未闭合；旧版本导入偏移不得继承到新版。

当前能交付的修复是桌面证据消费，不据此新增生产清理或限写执行器。后续必须补足同版本相关下游实现与运行行为证据，再按既定非空清理、双 writer 限写、关闭后持久恢复和必要数据保持验收；现有材料不足以安全推进这两项生产适配。本次不要求手机重跑同包，不发新采集包，不新设用户审批门。京东此前自动拒绝的正文分析仍停止；百度、Swiftgram 与完整同 SHA 云端/真机门也保持未完成。

验证：`python -B tests/run_private_shell_tests.py` 65 项、零跳过，380.975 秒，exit 0；共享 `test_technical_macho` 25 项、0.049 秒，exit 0。手机脚本和旧 ZIP 不变，未 SSH、提交或推送。归档说明、原件摘要、修复前后消费结果、性能 profile、源码 diff 和测试日志见项目根 `packages/采集报告/分析/20261206-result-SBWOFAhU-consumption/`。

## 2026-12-07：E阶段固定补读桌面链已实现，生产与交付门未闭合

已新增 `scripts/private_function_followup.py` 及最终10项回归并接入既有 private-shell CI入口：从封存Gurd receipt/安装/profile/header/完整函数表绑定精确入口，只为缺失正文分批；消费时从独立 `expected_target_vms` 重建计划拒绝摘要或请求变更。Shell导出前核对函数表pin、每target重置可选pin；consumer每target只解析一次大表。8KiB/函数、64KiB/target、32动作及最多3target保持不变。

真实header/table与明确合成缺失正文的Bash→consumer规模验证为40入口/996B、32+8，reader exit0、stderr空；修后consumer35.490秒。没有取得新的真实手机callee正文。39个函数声明长度≤20B、另一个628B，补读仅能增加静态依据，不证明活owner/writer/删除时同步或关闭恢复，不机械追加手机轮次。实现和范围见 `2026-12-07-gurd-function-followup.md`。

集中相关67项exit0（247.660秒）；环境兼容/非法类型2项先红后绿。完整Shell74项零跳过exit0（586.672秒）。独立审查唯一Important为自洽删请求/缺口可误收，修后10项补读exit0（54.000秒）、审查者独立复验闭合；最终consumer-only规模重放exit0（35.092秒）。独立目标与原始保存分支指令字的40项来源证明在 `tmp/gurd-followup-desktop-20261207/target-source-binding.json`。本轮无SSH、设备执行、commit、push或新手机包。B3五主体生产契约、C/G当前整组同SHA Apple/UIKit/Actions/Theos/deb、D集中真机行为仍未完成；Apple可由既有云端执行，尚未推送的原因是整组生产项未完成，并非云端不可用。京东被拒正文分析保持停止。

## 2026-12-07：真实Gurd补读已收取，弱runtime探针不执行

前节“未取得新手机正文”是当时桌面阶段状态，以下是后续实际结果。既有连接返回两份独立正式reader回执（32+8），当前41.4.0/414023、AwemeCore UUID `d26448fc2c5030919f29c0aa7f8b217b` 的40个精确入口、996B真实正文全部保存并经独立摘要复核；不造组合receipt。另一次固定导入解析9项resolved（最大新增导入预算2484B），一次固定常量范围96B均成功。执行进程退出记录现已收取exit0，原始receipt/recipe/task-result/binding在候选 `tmp/gurd-followup-device-20261207/`。

39短函数包含字段读取、参数搬运及尾跳；628B函数 `0x20b4671c` 存在9种导入符号、23条BL、对象同步/枚举和异常出口。其同步参数来自 `0x3cc8eec8`，clear/白名单读取另一槽 `0x3cc8ede0`；未证明运行时对象相同或不同，更未证明writer/clear/保留检查共享同步边界。clearCacheExceptWhitelist向该函数传scalar与CFString；96B真实header定位为 `__DATA_CONST,__cfstring`，不是C字符串，未取得文本。临时format.summary误标保留，不能据其控制字符定性日志；简易ADRP跟踪也不能证明全部静态pointer语义。

已审读现有scoped_runtime_session及旧Gurd生命周期/JS，确定旧41.2.0固定脚本不能直接用于当前版本：main UUID、代码窗、叶布局失配，且旧JS有一次try-lock。新版仅class/slot观察即使成功仍不能直接实现生产事务，没有足够收益，不部署、不为其请求新许可、不再沿静态callee无界补读。具体风险、次数、超时、stage/签名/server/attach/卸载detach/收尾边界、main身份fail-closed与真正事务证据要求见 `2026-12-07-gurd-runtime-decision.md` 及JSON。既有手机/SSH授权不能由历史pending状态自动否定，也不能拿来绕过原自动审查拒绝；京东被拒正文和历史cleanup路线保持停止。

本轮保存原件离线验证实际exit0：逐份receiptSHA/长度/transport与exit、40正文及996B、9符号、CFString段及两个32B结构全部核对；证据文件 `2026-12-07-gurd-runtime-offline-verification.json`。未执行runtime、未新修生产清理/限写、未提交推送。仍需Gurd当前owner/root/保留事务和writer/删除时共同边界；QQ当前owner/root/双writer及恢复；Swiftgram活桥接/ABI/索引事务；百度受支持主体淘汰事务；京东拒绝未解除。当前整组同SHA Apple Foundation/UIKit、Actions/Theos/deb及集中非空清理/限写/关闭恢复/必要数据保持均未闭合，不把报告整理算产品完成。
