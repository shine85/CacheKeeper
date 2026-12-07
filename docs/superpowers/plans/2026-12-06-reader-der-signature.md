# 自有读取器的现代权限签名

新文件，无旧版本。只修独立工具的开发侧构建与验收，不操作手机，不改变读取范围或权限，不提前推送产品。

## 证据与边界

result-vbRtVN8B 在启动自检返回 137，没有 main 标记或任何 APP 回执。执行副本只改变 RootHide 标记和第 0 代码页摘要；所有页摘要仍有效，不能认定签名损坏或确定 SIGKILL 来源。

封存二进制只有 XML entitlements 槽 5，无 DER 槽 7。Apple 的 Using the latest code signature format 说明 iOS 15 起要求 DER；这是独立可证的包格式缺陷，不是当前设备故障因果证明。原 Zig 交叉编译产物不能仅因存在 LC_CODE_SIGNATURE 就发布。

## 实施

1. 新增自有 reader 专用、只读的签名验收器：严格 arm64/MH_EXECUTE、命令边界、SuperBlob、唯一 CodeDirectory、全部 SHA256 页、XML/DER 槽和各自特殊槽摘要、固定最小权限语义一致性。不生成或修补签名。
2. 先让 XML-only 真包和伪签名结构夹具被拒绝；新建有效现代签名夹具并替换旧的 TEST 伪签名。覆盖错误页、权限扩大、DER 不一致、槽缺失、重复和截断。
3. prepare 在创建任何输出前调用验收器；不静默重签或降级。记录签名验收结果。
4. 开发侧使用固定发布、经 SHA256 核对的 rcodesign 0.29.0 对 Zig 同源产物签名；不全局安装、不使用证书/账号、不增加权限。保存命令、工具和原件身份，独立验证代码段不变。
5. 跑定向红绿、完整 private-dynamic 真实桌面组、新 ZIP 原字节入口与篡改阴性；手机真启动、五主体和整组 Apple/Actions/Theos/deb 门仍独立。

## 来源

- Apple: https://developer.apple.com/documentation/xcode/using-the-latest-code-signature-format
- 固定工具: https://github.com/indygreg/apple-platform-rs/releases/tag/apple-codesign/0.29.0
- DER 解析只接受本工具固定布尔权限的 Apple 应用字典表示；不做通用签名信任判断，不证明系统会接受或目标已运行。

## 12 月 6 日新上下文复核与仅自检交付

已复用现有 launcher 自检模式生成无参数封存包，拒绝全部参数，SCOPE 零 APP 查询/读取。独立复核发现并补齐 execSeg 与 __TEXT、固定 identifier 和已验字节直接封装三处门缺口；消费器将缺 main 标记改为未知，单列 selfCheckPassed 与 timeout 命令状态。新增用例先红后绿，最终 private-dynamic 148 项/244.409 秒/零跳过/exit0；原 ZIP 四场景及 43 项归档回读通过。新包 packages/诊断工具/2026-12-06-reader-selfcheck，未在手机运行，五主体与完整同 SHA 云验/集中真机验收仍未完成。
