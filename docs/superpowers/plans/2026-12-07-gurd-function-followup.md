# Gurd 有界函数补读实现计划

目标：复用现有固定 reader，从封存 Shell receipt 生成经精确函数入口验证的补读计划，并在消费时重新验证来源与请求；不授予生产缓存能力。

- 新建 scripts/private_function_followup.py：绑定源 receipt、安装字段、profile、header、functionStarts 和请求；已有正文复用，只为缺失正文分批，每 target 最多32个且正文最多64KiB，单函数8KiB，最多3个 target。
- 新建 tests/test_private_function_followup.py：先验证缺少接口导致的红灯，再测试真实 Bash reader/consumer、错身份/摘要/非入口/无后继/缺片/预算/已有正文复用。夹具明确为合成，不当作设备证据。
- 用真实 Gurd receipt 与已重算的40入口生成计划，再用保留 header/table 加合成正文做桌面链路规模测试；结果只能证明工具处理该表与身份，不证明取得真实缺失正文。
- 完成后运行固定 reader、Shell resume、Mach-O 回归和 diff 检查。当前不生成手机包、不提交推送；按实际证据评估下一步。

本文件和两个新代码文件无旧版本可备份。

## 2026-12-07 实施及证据边界

已实现源 receipt / installation / profile / header / functionStarts 摘要绑定；消费时重建整个计划并逐字比较，不能删 pin、换目标或换 recipe。精确入口和下一起点均必须存在，超8KiB函数不请求，已保存完整正文复用。Shell 在输出函数表和正文前检查表摘要，每个 target 重置可选 pin，避免继承环境或上一目标的值；消费端每目标只解码一次大表。

集中回归67项通过（247.660秒、exit0）；两项最后边界先复现旧配方继承摘要导致 exit1、空摘要类型导致 TypeError，修后2项通过（11.160秒、exit0）。完整 Shell 入口74项、零跳过通过（586.672秒、exit0）。独立审查发现自洽删目标与缺口会被误收，精准红灯已复现；`consume_plan` 现强制独立 `expected_target_vms`，最终10项补读回归通过（54.000秒、exit0），审查者独立内存复验确认唯一Important闭合。10项沿既有 private-shell CI入口执行；最终接口修正后未重跑无改动的昂贵Shell reader整套。

真实 Gurd header/完整表与明确合成的缺失正文已跑真实 Bash→consumer规模链：40入口按32+8、996B，reader exit0且stderr空。对保存输出运行修后消费者35.490秒、40正文全部通过。该结果 `syntheticMissingBodies=true`、`deviceExecuted=false`、`realGurdCalleeBodiesObtained=false`，不能称补齐了手机正文；旧重复解码的进程已自然结束，不用于新实现性能结论。

最终接口再次只消费相同已保存输出，exit0、35.092秒，40入口/996B通过，未重跑reader。独立原目标来自 `gurd-related-targets.json`，不是从plan取回；`target-source-binding.json` 将40目标逐一对应到原回执保留方法正文的真实ARM64分支指令字、方法SHA、来源selector，并绑定receipt/函数表/entry-audit/ledger摘要，验证exit0。结果入口在候选 `tmp/gurd-followup-desktop-20261207/`，最终测试日志在 `tmp/gurd-followup-review-green-20261207.log`。

补读收益有限且具体：39个声明函数不超过20B，另一个628B；没有真实正文前不推断它们是跳板或具体语义。996B只可能增加当前保留/clear相关静态实现证据，仍不能证明活owner/root、writer覆盖、删除时共同同步域或关闭恢复。源绑定建立于已封存且单独审核的技术回执；本接口的 parse_receipt 不代替整目录完整性/宿主行为审核。不生成新手机包、不重复已成功采集、不开放产品执行器。

原总体方案B3、C/G、D仍未完成：五主体各自最小运行契约未闭合；Apple Foundation/UIKit、当前整组同SHA Actions/Theos/deb和集中真机行为尚未验证。京东此前拒绝的正文分析保持停止。
