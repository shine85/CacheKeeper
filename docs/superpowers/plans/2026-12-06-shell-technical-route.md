# 现有手机工具的有界技术读取

目标：复用已成功执行过的 Bash / od / awk 路径，在一次运行内定位 Gurd、QQ、京东固定类和方法。目标来源仍为 private_dynamic_profiles.py，不再依赖新 native reader 启动。

真实当前 Gurd 137681 类；逐类最少 15.4 MB 的 class/RO 读取已超过旧 8 MiB 实现上限。改为指定技术 section 的流式反向索引：classname → RO.name → class.data → classlist，以及 methname → selrefs → own method。手机本地累计技术读取明确限制 128 MiB，导出仍 8 MiB、单方法 8192 B、正文总 65536 B、单主体 180 秒、批次 600 秒。扫描临时数据只保留命中行；不读数据容器，不导出整个应用。

实现：单一生成器把现有 catalog 和有限 header/scan AWK 放入 Shell；桌面通过既有 technical_macho.py 验证命中链、方法表、函数边界与身份。扫描唯一性作为读取器声明，与桌面能够复验的原字节明确分开。

- [x] 真实 Bash 小镜像 absolute / relative 正例及重复、越界、加密、chained 失败路径。
- [x] 137681 类、真实 Gurd 技术节尺寸和 6.8 MB function-starts 表的完整读取与桌面消费。
- [x] 原入口组包回读、缺工具/篡改/部分失败与独立审查。

本轮不把工具本身通过当成五主体安全适配完成；百度和 Swiftgram 的原缺口仍独立存在。设备实际性能与目标命中须以一次真实执行回执证明。


开发侧验收已完成：真实规模 collector 96.172秒，137681类/6owner/42method，132616589B扫描/6809442B导出，独立消费无缺口。三目标实际ZIP入口得到42/10/29方法与根退出0；失败/信号/篡改回归通过。旧固定recipe单例首次并行超时，隔离复跑在原timeout参数下通过，竞争原因未证。CI已接private-shell独立组；本轮无提交推送、无手机执行。

封存包：`packages/诊断工具/2026-12-06-private-shell-batch/CacheKeeper-Private-Shell-Batch-20261206.zip`，SHA256 `c56e7b57e98efdcf9d3039130b8790664a743d93778fa9a810e8a4f929598c2f`。旧native SIGBUS根因未闭合；新路线绕开该可执行文件，不能称其已修复。五主体行为、同SHA完整云端构建/验包与集中真机验收仍未完成。
