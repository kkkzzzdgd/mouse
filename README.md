# Mouse

Mouse 是一款仅面向 iOS（iPhone + iPad）的原生影视聚合播放器：导入你自己的订阅配置后，在同一套界面里浏览、搜索、选集播放，并随时切到电视直播。

- **不内置任何内容源**：所有站点、直播与解析接口都来自用户自行添加的配置；本项目不分发任何影视内容。
- 仅 iOS 16+，Swift + SwiftUI 原生实现，AGPL-3.0 开源，以自签 / 侧载方式分发。
- 当前阶段：**M1 核心平台**（订阅配置解析、站点协议、领域模型，全部可在 Windows / Linux 上单测）。功能里程碑见 `docs/adr/`。

> 项目处于早期开发，尚不可日用。

## 仓库结构

```
Packages/MouseCore/   纯 Swift 核心：不依赖 Apple 框架，Windows / Linux / macOS / iOS 都能编译测试
  MouseModels/          配置与内容领域模型（Site / VodConfig / VodItem / VodDetail…），宽容 JSON、请求头、Base64
  MouseConfig/          订阅地址与载体解码（<pre>、Base64、2423 AES、;pk;）、RFC 3986 相对地址、多仓与 CMS 接口清单
  MouseCms/             苹果 CMS 协议客户端：请求构造、JSON / XML 解析、分页与拼写的回退链
  MouseSupport/         建构信息、脱敏、LRU 缓存
Mouse/                iOS App 目标（组合根、资源、String Catalogs）
MouseUITests/         XCUITest
project.yml           XcodeGen 工程定义（Mouse.xcodeproj 由它生成，不入库）
scripts/ci/           CI 辅助脚本（选模拟器、打包 IPA）
scripts/dev/          开发辅助脚本
docs/adr/             架构决策记录
.github/workflows/    Core（三平台测试 + lint）· iOS（模拟器构建与 UI 测试）· Dogfood（未签名 IPA）
```

依赖方向只准向下：`Mouse` → `MouseFeatures`（后续）→ 领域服务 → `MouseCore`。`MouseCore` 禁止 import Apple 平台框架（SwiftLint 规则 `core_is_platform_agnostic` 强制）。

## 开发

### 没有 Mac 也能做的事（Windows / Linux）

1. 安装 Swift 6.4.4。Windows 上：`winget install --id Swift.Toolchain -e --source winget`（需要 VS 2022 的“使用 C++ 的桌面开发”工作负载与 Windows SDK）。
2. 跑核心包测试：`swift test --package-path Packages/MouseCore`
3. 格式化：`swift-format format --in-place --configuration .swift-format --recursive Packages Mouse MouseUITests`

### 有 Mac

1. `brew install xcodegen`
2. `xcodegen generate`
3. 打开 `Mouse.xcodeproj`；不要提交它。

### CI

| 工作流 | 触发 | 内容 |
|---|---|---|
| Core | push / PR | ubuntu + windows + macos `swift test`；swift-format 严格 lint；SwiftLint |
| iOS | push / PR | XcodeGen 生成工程，iPhone 与 iPad 模拟器构建并跑 UI 测试 |
| Dogfood | 手动 / `v*` tag | Release 真机构建（未签名）→ IPA + SHA256SUMS，tag 时附加到 Release |

## 安装到设备

在 Actions → *Dogfood* 的运行结果里下载 `Mouse-x.y.z+b.ipa`，用 AltStore、SideStore 或 Sideloadly 安装；这些工具会用你自己的 Apple ID 重签，不需要开发者证书。

## 质量门禁

- Swift 6 语言模式 + 严格并发，警告即错误。
- `swift-format` 负责格式，SwiftLint 负责 lint，两者都在 CI 里 `--strict`。
- 新增逻辑先有能在 Windows 上失败的测试，再进 CI。

## 许可证与致谢

AGPL-3.0，全文见 [LICENSE](LICENSE)。行为规格与部分资产来自 CatTV（AVBox 分支）与修狗TV，详见 [NOTICE.md](NOTICE.md)。
