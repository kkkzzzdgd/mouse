# Notice

Mouse 是独立项目，与下列项目无隶属关系。它们的行为规格、接口约定或部分资产被参考、移植或复用，特此致谢；原始版权归各自作者所有。

| 项目 | 许可证 | 在 Mouse 中的用途 |
|---|---|---|
| AVBox（XiaochangXu）、TVBoxOS、FongMi/TV、CatTV（cx342662） | AGPL-3.0 | TVBox 配置格式与解析语义、播放重试与换源策略、JS 宿主 API 规格、部分数据资产的来源 |
| 修狗TV xiugou-tv（qfw66） | GPL-3.0 | 聚合搜索、自动换线、跨站换源、弹幕与直播的语义；`android-bridge` 中的 CatVod 契约与 `android.*` 垫片源码供内嵌 JVM 使用 |

以下组件在后续里程碑引入，届时补充具体版本与许可证全文：

- OpenJDK Mobile（openjdk/mobile）— GPLv2 with Classpath Exception — 内嵌 JVM，用于运行 JAR 爬虫。
- libmpv / FFmpeg（经 MPVKit 或等价分发）— GPL / LGPL — 兼容性播放内核。

已引入的第三方组件：

- GRDB.swift 7.x（groue/GRDB.swift）— MIT — `MousePersistence` 的 SQLite 访问层。
- crypto-js 4.2.0（brix/crypto-js）— MIT — `MouseSpiderJS` 测试夹具中用于验证 JS 宿主能加载并运行真实加密脚本（经修狗TV 的 `xptv-runtime.js` 资源转引）。

SwiftPM 依赖的许可证由各自的仓库与 `Package.resolved` 追溯；引入首个二进制依赖时，本文件会改为由工具生成的第三方许可清单。
