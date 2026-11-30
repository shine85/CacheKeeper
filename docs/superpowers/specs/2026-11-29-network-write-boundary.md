# NSURLCache 公开存储入口限写规格

## 目标

首次开启策略前已存在、且未被 `sharedURLCache` 或容量 setter 发现的 NSURLCache，也必须在 CacheKeeper prevent 模式下限制新增磁盘响应。限制只作用于 NSURLCache 的两个公开存储入口；关闭后原响应对象与原存储策略透传。

## 行为契约

- hook `storeCachedResponse:forRequest:` 与 `storeCachedResponse:forDataTask:`。
- prevent 开启时，只把 `NSURLCacheStorageAllowed` 转成 `NSURLCacheStorageAllowedInMemoryOnly`；保留 `NSURLResponse`、data、userInfo 的公开值。已是内存限定或禁止存储的策略不升级。
- prevent 关闭、nil 响应及原本更严格的策略均转发原对象；Foundation 原生异常不捕获吞掉。
- 配置必须确认容量 setter 与两个存储入口都取得原 IMP，任何一个缺失都报告未完整应用。每个入口在线性化点读取一次策略快照；关闭发生在快照之后的在途调用不追溯撤销，关闭返回后新开始的调用应透传。策略快照锁内只读取布尔配置。响应字段 getter、转换对象构造、原 Foundation 调用及其他 Foundation 访问均在锁外；存储 hook 不读取/设置容量。
- 如果 dataTask 原入口内部委托给 request 入口，转换结果的 `AllowedInMemoryOnly` 策略必须使内层入口幂等透传同一响应；不得因嵌套再次构造或升级策略，也不需要额外线程局部对象状态。
- 限制时会创建 Foundation 基类响应；仅承诺公开响应/data/userInfo，不承诺调用方 `NSCachedURLResponse` 子类额外状态或对象 identity。策略关闭时透传原对象与策略。

## 验收

使用真实 macOS Foundation I/O 和独立进程 verifier。分别覆盖 path 与 directoryURL 构造器；在第一次启用前创建非共享、具有非零 memoryCapacity 与 diskCapacity 的对象。启用后两个入口写非空 Allowed payload：生产进程内可读，verifier 进程不可读；关闭后同对象通过两个入口写新 payload，verifier 必须能读取，且响应/data/userInfo 与预期相符。覆盖 Already InMemoryOnly、NotAllowed、策略开关切换、nil 调用与未安装 hook 时 Foundation 的实际行为一致，以及关闭透传。nil 的结果以当前 Foundation 运行时基线为准，不假设必须抛异常。固定 0.7.2-238.1 源码必须在第一个受限磁盘条目的独立进程读取断言精准失败；当前源码 path/URL 两种构造方式均通过。

该测试证明 macOS Foundation 存储契约，不替代 iOS CFNetwork、Substrate 注入、WebKit、磁盘物理释放或真机业务行为验证。Windows 缺少 xcrun/Foundation 时 runner 报 UNAVAILABLE/退出 2。
