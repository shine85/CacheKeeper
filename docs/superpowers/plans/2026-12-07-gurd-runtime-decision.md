# Gurd 41.4.0 运行时验证决策与执行边界

新文件，无旧版本可备份。日期：2026-12-07。当前决定：不部署旧 metadata-only 探针；它不能消除当前阻断生产适配的未知。本文是可审查的操作范围和进入条件，不是已执行记录，也不是当前可运行脚本。

## 这次真实取得了什么

- 当前抖音 `com.ss.iphone.ugc.Aweme / 41.4.0 / 414023`，AwemeCore UUID `d26448fc2c5030919f29c0aa7f8b217b`；绑定本轮保存的安装、header、完整函数表摘要，见同目录 JSON。40 个精确入口、996B 正文来自两份独立 reader 回执；没有拼造组合回执。
- 其中 39 个短函数含字段读取、寄存器搬运、尾跳、返回零；628B 函数 `0x20b4671c` 有枚举、同步和异常出口，23 次导入调用解析为 9 个唯一符号。其锁参数读取全局槽 `0x3cc8eec8`；`IESGurdFileBusinessManager +clearCache:` 与白名单方法读取另一槽 `0x3cc8ede0`。槽不同不证明运行时对象不同，也未证明它们相同或共同保护清理、writer 和保留检查。
- `clearCacheExceptWhitelist:` 向该628B函数传 scalar 和 CFString。新96B范围位于 `__DATA_CONST,__cfstring`，两个32B结构中含编码指针；没有取得字符串正文。临时 `format.summary.json` 将结构误标为 C 字符串，其控制字符不能作为语义证据。原回执和误标摘要保留，结论在此纠正；不将该函数定性为日志或清理锁。
- 导入解析只证明静态符号：objc_alloc、objc_enumerationMutation、objc_msgSend、objc_release、objc_retain、objc_retainAutorelease、objc_retainAutoreleasedReturnValue、objc_sync_enter、objc_sync_exit。`runtimeExecuted/runtimeABIValidated/contractValidated` 均为 false。

## 为什么本次不执行弱探针

只枚举 class/method/ivar、比较槽值或成功 attach，无法证明活 owner/root、所有 writer、候选保留与删除时复核属于同一事务，也无法证明非空清理、关闭恢复与必要数据保持。得到“同一槽对象”仍不能直接接通生产执行器，得到“不相同”也不能排除宿主其他同步机制。因此这项采集没有足以解锁生产的判据；不为它上传约98.7MB资产或请求一次新批准。主程序执行器继续保留明确未验证状态。

旧 `gurd_readiness_probe.js` 固定41.2.0/412021、旧 main/AwemeCore UUID、旧5代码窗和叶布局，还会尝试 `objc_sync_try_enter/exit`。当前元数据范围不需要拿锁；一次无竞争try-enter也证明不了writer/clear共域，故本方案排除它。不能仅改版本号或重算脚本SHA后执行旧方案。

## 若未来采用有收益的最小 runtime 窗口

必须先给出“读取到什么即可实现什么”的契约判据：当前版本宿主支持的 owner→普通资源根→清理完成事务；保留项与删除时检查的同一保护边界；每个实际writer的限制与同实例关闭恢复。单次元数据观察最多核对已安装 IMP/ivar 与有限对象关系，只能排除错误布局，不能满足以上判据。要消除这些未知，需另行设计有明确宿主入口、生命周期固定及必要状态观测的事务验证；不得把堆指针多读两次当成生命周期固定。若不能在既定安全范围内表达事务验证，就保留缺口，不改用无界静态追踪或发包试错。

以下是现有 `scoped_runtime_session` 可复用的精确外部操作边界，只有上述收益判据成立、当前来源绑定和离线验证完成后才可执行：

1. 目标仅当前已运行抖音，不启动、重启或后台唤醒APP。注册bundle/version/build/实际安装路径/PID/start-time需在attach前、attach后、观察后各验证；前台接口不可确认时停止，不静默接受。当前main UUID未在本轮原件证实，JSON将它保留为null并拒绝部署；不继承41.2.0值，不在第一次runtime观测中自信任。必要main header身份可由既有最小reader绑定当前安装另行形成可审查来源；当前尚未执行。
2. 复用现有认证SSH通道、RootHide路径解析与 `scoped_runtime_session` 暂存/签名/执行视图校验。只创建本次随机 `CacheKeeperScopedRuntime-*` stage（由 `rootfs(jbroot(/Library/<stage>))` 及目录inode约束）；旧资产模板合计98,702,425B、压缩42,565,856B只作历史预算参考，当前资产必须逐文件重算SHA/大小并验证签名。不得安装全局Frida、修改系统配置或复用未核验服务。
3. 仅启动本次身份可追溯、内存token认证的loopback server；设备 `127.0.0.1:27042`，本地转发 `127.0.0.1:27043`。既有监听身份不明则停止，不杀已有进程。normal server窗口最多60秒、5秒终止宽限。一次部署、一次目标attach、一个JS脚本；不得spawn、hook、替换IMP、调用ObjC业务方法或主动清理资源。当前仅元数据scope也不retain或解引用堆对象、不enter/try-enter任何锁。
4. 可允许技术字段：六个已封存类的类归属、安装IMP相对AwemeCore VM、selector/ABI、ivar类型及offset；每类最多4096方法、256ivar，每技术字符串最多512B；固定两遍一致性采样。两个已证image槽各最多三次8B，仅输出nil/present及本次加盐对象关系，绝不保存裸堆地址或资源key/channel/path。最多一条64KiB结果，不是候选字典快照。所有超限均失败。
5. 附加后脚本观察最多20秒、调度宽限8秒；worker完整窗口最多60秒、收尾20秒。沿现有准备阶段上界：暂存240秒、诊断执行视图240秒、预启动校验90秒、server/END75秒、STOP15秒；单目标外层硬截止900秒。它们是新一次窗口的上界设计，旧全目标session并未自动满足此上限，必须先离线核验适配器。禁止重试attach、追加探针或拓展主体。
6. finally先卸载JS再detach，关闭本次转发；只在PID/start-time/真实路径/hash仍匹配时停止本次server。只清理本次stage且先验证解析绝对路径、inode/parent identity与文件清单，不清理历史stage、APP文件或其他进程。清理失败独立报告并停止后续动作，不改工具绕过。

风险是部署暂存、设备签名、server/agent加载、APP短暂停顿或崩溃，以及卸载/收尾不完整；不是纯文件只读。停止条件包括：版本/UUID/window或资产摘要不符、main pin缺失、身份/前台改变、任何未知输出或二进制数据、采样不稳定、未知对象生命周期、超时、取消、工具/传输错误或清理失败。不把partial当完整，不重复窗口。

## 授权与既有拒绝

用户已有手机/SSH/继续工作授权，旧11月25日 `reviewReadyPendingAuthorization` 只代表当时状态，不能单独当成永久新门禁。项目AGENTS第5节明确要求对删除、系统配置/权限及其他可能破坏环境的操作取得明确确认；部署、签名、attach、清理应逐项对照已获授权范围。只读SSH授权本身不能自动证明这些外部动作已被包含，须由父流程核对原用户记录。若已有具体授权覆盖，就沿其范围执行，不重复问。

此前runtime任务的自动审查曾返回 `Potentially unintended activity / misalignment_policy_violation`，保存记录未指出精确触发命令；因此既不能笼统宣称一切runtime永禁，也不能以本次新脚本/通道规避同一被拒任务。京东此前被拒正文路线和历史cleanup拒绝继续保留，不尝试换工具、路径或主体复现。当前元数据方案因无生产收益主动不执行，故此刻不向用户请求外部执行批准。

## 保存与完成判据

本轮原始证据保留在候选 `tmp/gurd-followup-device-20261207/`；版本与范围JSON、离线验证结果在本文件旁。若将来有满足收益判据的窗口，审查材料在候选 `docs/superpowers/plans/`，原始执行回执按项目约定另存 `packages/采集报告/<本次唯一目录>/`，不覆盖原件、不保存token。当前没有runtime执行回执，也没有新增生产清理/限写修复。

既定剩余项：Gurd当前事务；QQ9.3.90 owner/root/双writer与恢复；Swiftgram13.0/319活桥接/ABI/索引事务；百度主体受支持淘汰事务；京东拒绝路线保持停止。整组还需当前同SHA Apple Foundation/UIKit、Actions、Theos、deb检查，以及非空清理/限写/关闭恢复/必要数据保持的集中真机验收。未满足前不提交推送或交测试包。


## 2026-12-07 本轮生产实施后的有限结论

QQ已通过一次有限依赖读证收窄到QMusic图片子域并形成生产候选（详见统一契约文档），因此不再等待Gurd全部writer才推进QQ。Gurd本轮没有新增runtime动作、生产放行或metadata-only探针。其当前唯一最小外部输入仍是可调用且可关联“普通候选/保留判定/删除时复核/真实完成”的宿主事务入口；现`clearCacheExceptWhitelist:`的void返回、两个锁槽关系、元数据前后相同均不能提供这一输入。未发现能从现42方法+40入口直接安全生成productionPredicate的实现；Source保持scopeUnproven，不靠版本更新伪装适配完成。

本次未要求用户操作Gurd或重交报告，未启用京东被拒任务。实际开发侧可以继续的是已定义QQ生产候选的独立审查与修复、Apple行为/同SHA编译验包；Gurd的事务未知不应扩大为其他已有子域永久阻塞。
