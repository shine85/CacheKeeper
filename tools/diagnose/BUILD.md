# CI 构建与核验

收到手机生成的 `report.json` 后，开发侧在仓库根目录运行一次汇总命令。

```sh
python3 scripts/device_collection_phase_report.py --phone-report path/to/report.json
```

先看 `cleanupProducers`。只有报告已结束、前后保存快照均完整且时间顺序有效时，才按应用比较清理轮次。完整历史最多保留 16 轮，压缩摘要最多保留 2 轮。只统计后一次新增且结束时间在两次快照之间的轮次。没有轮次编号的最小摘要、重复编号和损坏历史计入 `uncomparedApps`，缺少可靠版本的新增轮次单列 `unknownVersionRounds`。输出不含应用名、路径或轮次编号。

`matchingRounds` 和 `differentRounds` 比较该轮插件与采集工具的版本。不同版本时，先核对面板显示的上次检测响应，更新后重载桌面并重新检测，重新打开目标应用。是否清理了非空缓存、是否限制新写入和关闭后是否恢复，仍需分别核验。报告为 `partial` 时，即使两份保存快照完整，也不能据此通过整体验收。

汇总结果分别在 `miHomeImageRecovery`、`qqQMusicImageRecovery`、`baiduOrdinaryImageRecovery` 中判读米家普通图片、QQ QMusic 异步图片和百度普通图片的同对象关闭恢复。同一对象和同一种写入方法需先拦截非空写入，再于关闭限制后转交新的非空写入；来源、安装版本、进程和策略代次不符或证据被截断时不能判为观察到恢复。QQ 仅接固定 `qqImageFingerprint` 的异步 writer，百度仅接固定 `imageFingerprint` 普通图片；这些结果不覆盖 QQ 全部缓存或网盘主体资源。文件是否持久保存仍需实际读回验证。需要米家单独的判读退出码时，使用 `python3 scripts/mihome_image_recovery.py path/to/report.json`。退出码 0 表示观察到该顺序，1 表示证据不足，2 表示输入无效。

汇总结果在 `gurd` 中列出抖音最后保存的操作，在 `newOperationPair` 中判读首末快照之间新出现的两条连续回执。它核对生产者、宿主安装版本、操作序号、非空候选和提交状态，两轮均须有完整的前后采样。报告压缩时保留最近两轮。若采集前的历史缺失、序号倒退，或压缩后留存的序号无法与先前最后一轮衔接，结果为证据不足。每个事件没有独立时间戳，宿主也可能延后发布回执。操作是否发生在观察窗口内、实际释放的空间以及白名单和业务数据是否保留，均须单独验证。

如只需要四个固定字段，可执行 `python3 scripts/gurd_operation_pair.py path/to/report.json`。退出码 0 表示观察到新增回执对，1 表示证据不足，2 表示报告无效。当前识别的契约对应抖音 41.2.0/412021；已采当前 41.4.0/414023 的保留、删除和完成事务仍未闭合，不能用旧回执或技术读取成功放行新版本。

独立诊断和验证目标不加入插件 deb；在现有 RootHide Theos、SDK 16.5 环境完成插件构建后，使用同一 `THEOS`：

```sh
make -C tools/diagnose clean
make -C tools/diagnose all CK_DIAGNOSE_VERSION="$PACKAGE_VERSION" CK_DIAGNOSE_SOURCE="$GITHUB_SHA"
make -C tools/verify clean
make -C tools/verify all CK_VERIFY_VERSION="$PACKAGE_VERSION" CK_VERIFY_SOURCE="$GITHUB_SHA"
python3 tools/diagnose/package.py --binary tools/diagnose/.theos/obj/ckdiagnose --verifier tools/verify/.theos/obj/ckverify --output "packages/CacheKeeper-Diagnostics-$PACKAGE_VERSION.zip" --version "$PACKAGE_VERSION" --source "$GITHUB_SHA"
```

`PACKAGE_VERSION` 沿主 CI 现有已生成完整版本号。`FINALPACKAGE=1`、非调试构建的 Theos 合并且签名目标分别为各目标目录内的 `.theos/obj/ckdiagnose` 和 `.theos/obj/ckverify`；如果当前 Theos 产物路径不同，CI 必须查明确切单个目标后传入，不能跳过验包或随意取第一个文件。

`package.py` 真实执行 `lipo -archs`，分别拆出 arm64/arm64e 后各自执行 `otool -L`、`ldid -e`，要求两个工具的两架构均含 RootHide 依赖 `@loader_path/.jbroot/usr/lib/libroothide.dylib`；`ckverify` 还必须链接设备已有的 `@loader_path/.jbroot/usr/lib/libsubstrate.dylib`，其他依赖仅系统库/框架。诊断工具和验证工具的 entitlement 分别逐项匹配各自源文件，后者不含 APP 容器读取权限。每个 slice 还必须含当前完整版本和 source SHA；验证工具必须为 `ios-system-hook` 范围且不含桌面 shim 标记。ZIP 不携带 Hook 动态库。

交付 ZIP 固定五项：`CacheKeeper-Diagnostics/ckdiagnose`、`ckverify`、`run.sh`、`README.md`、`manifest.json`。manifest 含逐文件 SHA256/大小、完整版本、source SHA、架构、装载依赖和验证工具范围；不包含设备已有报告/用户资料/旧 runtime 工具。ZIP 创建后回读逐字节核对；它不声明手机执行已验证。

原生测试：

```sh
python3 tests/run_network_device_verification_tests.py
python3 tests/run_verification_session_tests.py
python3 tests/run_standalone_diagnostics_tests.py
python3 -m unittest tests.test_network_verification_package tests.test_diagnostic_package tests.test_standalone_launcher -v
```

前三条需要 macOS/xcrun：分别验证真实 Foundation 缓存写入/同对象恢复/跨进程读回与精确行为红例、真实子进程编排与失败收尾、只读采集链及首观察样本握手。Windows 必须返回 UNAVAILABLE，不能当 PASS。包检查和启动器测试可在支持的平台独立运行；mock 外部工具输出只证明包校验规则，不能替代 Theos 编译、真实二进制核验或 iOS Hook 执行。

RootHide shell 使用 libvroot，`ln -s / .jbroot` 的 `/` 会由 `vroot_symlink` 转为当前原生越狱根；不可把已转换的 `jbroot /` 输出再传入 `ln`。启动入口随后用 `stat -L` 核库的设备号/inode与官方 `rootfs(jbroot(...))` 目标一致才运行。相同源码参考：roothide/Developer `roothide.md`、`interface.md`、`vroot.md`；roothide/libroothide `vroot.c` 的 `VROOT_API_NAME(symlink)`。这解决工具目录依赖映射，仍须单独记录手机实际运行。

`stat -c` 为当前 RootHide bootstrap 的 GNU 形式：此前成功设备批采的 `ckb_identity` 使用 `stat -c '%d|%i|%f|%s|%Y|%Z'` 并有 completed/exit 0 回执，不只检查命令是否存在。当前运行仍需 `stat -L -c` 返回成功；不支持参数时脚本失败退出，不打印 started，也不安装替代工具。
