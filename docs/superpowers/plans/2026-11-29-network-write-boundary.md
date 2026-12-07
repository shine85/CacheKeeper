# URLCache 存储入口与关闭恢复实现计划

**目标：** 首次开启前已经存在的非共享 URLCache，在两个公开存储入口也遵守限写；关闭后同一对象恢复原请求的持久写入。

**架构：** 复用既有策略锁和容量账本，store热路径只将 Allowed 单向转换为 AllowedInMemoryOnly；不扫描磁盘、不调用容量setter、不建立第二套状态。nil、关闭状态和更严格策略透传原对象，公开response/data/userInfo保留；响应getter、构造和Foundation原调用均在锁外。

**规格：** `../specs/2026-11-29-network-write-boundary.md`；整体目标与五私有主体见 `../../2026-11-29-最终落地修订方案.md`。用户已授权隔离诊断与整组交付，不把诊断分支当发布分支。

## 现有实现与测试入口

- `AxsCacheKeeperNetworkCache.m` 已在main `1e9c550…`包含request/task两个store hook、完整原IMP门控；旧初始化、最新容量请求、关闭恢复与并发修复保持。
- `tests/cache_mode_behavior_tests.m` 在首次配置前创建非shared对象，path/URL均覆盖真实128KiB payload、内存可读、跨进程不落盘、关闭后同对象持久化、再次开启禁写、nil原行为和严格策略。
- `tests/network_cache_tests.m` 透明观察Foundation原IMP，验证公开字段、限制降级和关闭原对象透传；request/task各用独立观察值，避免内部委托覆盖证据。
- `tests/run_cache_mode_behavior_tests.py` 固定238.1 `f1fa0bbf7d6ff50eb5633550a0d9c1345eeac28a` 精准RED，保留memory-loss/lost-restore反例；task读回不回调必须显式失败，不能当缓存miss。
- 编排静态契约保护hook前置门控、锁边界、两入口转发与读取超时。它不代替Foundation、Substrate或iOS行为验证。

## 已核实根因与真实证据

`46536753539` / `4d26676c…` 的三项精准RED都符合预期，最终GREEN失败为request/task MemoryOnly均nil；不能把预期RED当成新实现失败。

诊断 `46558603841` / `15382489…` 的48组未hook Apple Foundation对照证明：两初始化器与request/暂停task/活动task，1MiB内存+128KiB MemoryOnly均无法读回；200ms后不变；8MiB同payload均可读，48B在1MiB亦可读。暂停task真实有currentRequest且可缓存。旧文档关于“暂停task缺currentRequest因此no-op”的根因断言已被反证；swift-corelibs仅能作接口比较。

候选保留128KiB非空payload，把测试内存设为已实证可接纳的8MiB，并在首次hook前对request/task执行同payload/MemoryOnly阳性对照。生产代码不因测试夹具容量问题改变。

`46559288133` / `a31bb5d4…` 的定向cache-mode通过三项精准RED及两初始化器真实限写/内存保留/关闭恢复的跨进程GREEN。storagePolicy读回只作附加兼容性检查，持久化结论以独立进程为准。此run未执行Theos/UIKit/图片SDK/deb，不能当整包通过。

## 最终候选验收门

- [x] 真实Apple Foundation配对对照定位夹具容量问题，移除未证的task根因解释。
- [x] 修正夹具后的定向精准RED/GREEN已由上列诊断SHA证明。
- [x] 独立审查识别并修正读取超时误判miss、双入口观察值相互覆盖；新增本地源码回归先RED后GREEN。
- [x] 最终候选SHA运行完整native（含初始化/网络并发/独立工具）、UIKit和全部真实图片SDK套件。新增task不回调反例必须命中唯一timeout断言。
- [x] 同SHA RootHide Theos编译、deb和arm64/arm64e签名工具ZIP核验；Release保持完整依赖门。
- [x] 下载成功产物复核package/version/source、成员、签名/架构、SHA256及完整日志；通过后提供集中真机步骤。
- [ ] iOS真实注入的非空写入→限写→关闭持久恢复与必要数据保持；五私有主体和iOS17/卸载恢复按整体方案独立列未完成。

Windows本机无xcrun，不能运行Apple Foundation；可继续用已授权GitHub hosted macOS完成云端门。没有self-hosted runner不阻断该路线。独立工具早已在总native入口注册，避免重复增设步骤；报告完整性修复不等于真实清理或禁写效果。


## 后续同SHA证据

- `0927182…` / `46561122904` 完整门已全过：63/63原生（含task超时反例、网络并发、独立工具）、六图片SDK、UIKit、Theos/deb/ZIP与Release。250.1下载验身份/架构/清单/SHA及ZIP源码通过；并非真机验收。
- 一次运行时间线随后补齐并由 `15bae92d…` / `46567170207` 定向真实collector RED/GREEN通过。最终整合仍要新的完整同SHA门；URLCache生产源码未改，但不能用前次run替代最终树。


## 252.1 已归档结果与后续执行

最终 `b25062830c198b3504a5da1a771107f1abddd411` / run `46568216967` 的完整 Actions 已完成且全部成功；本段更新上文当时尚待完整构建的历史状态。原生 63/63、六图片 SDK、UIKit 九套、Theos/deb/双架构工具及 Release 的同 SHA 原件已归档 `packages/验收证据/0.7.2-252.1/`，以上开发侧三门据此勾选，未重跑测试。

252.1 当前手机两份独立报告已完成；彩云天气/米家取得图片 SDK 非空限写、同 action 非空清理和关闭后新实例转交。它们不是 URLCache 持久化实测，也不证明同实例即时恢复。真实 iOS 门继续未勾选。

下一步按 [252.1 后最终交付实施计划](2026-12-01-post-252-final-delivery.md) 执行：开发侧先准备自有数据设备验证与私有契约工作，不重复全机容量采集。新工具尚未实现，不以本文计划充当交付。

## 2026-12-01：254.1 诊断候选开发验证结论（未发布）

诊断提交 `207b11820140e170f1380e7ba31b52ab0f014db7` 的 Actions `46626410008`（#254）整体成功：11个验证/构建作业成功，Release因诊断分支预期跳过；main保持b250628，没有发布254.1。

新增自有网络验证工具已完成开发侧验收：生产URLCache核心同对象允许→限制→关闭、path/url及request/task、独立新进程读回、缺实现精确RED、两项生产变异RED、失败/身份/路径边界均实际运行；一次入口完成自测、首观察样本落盘握手、失败保留和只读报告。macOS使用Hook shim，iOS只完成双架构构建/签名/依赖核验；当前手机系统Hook执行及第三方APP注入仍未验证。

本次完整证据：65原生组PASS；采集94项PASS；六固定SDK共246正常方法+6精准RED/0skip；UIKit9套27阶段，165实际正常方法+4精准RED；Theos deb与双工具ZIP构建通过。下载产物按GitHub原始artifact摘要、同SHA归属与解包字节核对，五二进制十切片的架构、依赖、版本、代码页及权限绑定通过。耐久证据入口为项目根 `packages/验收证据/0.7.2-254.1/验收结论.md`，归档明确为未发布诊断候选。

工作包A的源码、真实开发测试及合包门已闭合；C的诊断分支同SHA验证/验包已闭合，正式main整组集成与Release尚未进行。B3/B4五主体实际执行器和宿主效果、D手机一次验收均未完成。具体可实施条件与已排除路线见 `docs/2026-12-01-五主体适配契约与实施边界.md` 的最后一节：技术原件/匹配接口不足与既往设备执行审核拒绝是两个独立问题，不互相替代。

将来正式交付后，手机只需解压完整工具并运行一次 `sh run.sh`，等待明确“可以开始操作”；若提示“请勿做功能验收”，停止模式操作并保留报告；出现完成.txt后回传同目录report.json即可。该流程已开发验证，但本轮未发布、不要求用户现在安装候选包或重复采集。
