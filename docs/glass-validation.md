# Lumina 玻璃渲染验证

2026-12-01，在 Windows 上使用 Flutter 3.50.1、Dart 3.14.0。此次交付围绕 Lumina 自己的玻璃控件、绘制代码和着色器完成，依赖清单沿用原项目。

## 渲染与交互

`GlassCaptureHost` 按绘制顺序为玻璃收集已经画出的内容。同一层可以共用一张纹理，采样区和内容都匹配时还可合并区域。真正覆盖下层玻璃的透镜使用后续层。纹理在背景变化时更新，区域预留、区域分页和资源释放都由宿主管理。菜单使用展开终点作为预留范围，搜索框收起时按按钮的实际范围取样。[共享背景](../lib/design/glass_capture.dart) · [材质与退化路径](../lib/design/glass.dart)

阅读工具坞的标记、钢笔和橡皮在同一套 24 单位网格中绘制，以连续的选中进度控制填充和线宽。浮起的透镜使用独立材质。弹簧到达目标后停止请求帧，收到后续拖动会恢复。现有圆角块距离场扩展到六个任意位置的块，支持工具间的连接和菜单液滴。通用 SVG 路径的光学折射仍属于后续能力。[工具图标](../lib/widgets/reader/tool_glyph.dart) · [着色器](../shaders/liquid_glass.frag)

## Windows 真实界面对照

基线使用改造前的项目代码，最终版使用同一个测试入口。两版均以 Windows x64 profile 构建，在同一台工作站顺序运行。测试程序生成 32 本书的列表，并用实际 PDF 阅读器显示一份 18 页的文档。滚动场景先预热，再让页面走同一段距离。菜单、搜索和工具拖动都经过实际界面控件。测试程序使用独立的临时书架。[复现入口](../lib/dev/glass_profile.dart)

下表以毫秒为单位。每个场景记录约 200 至 310 帧，P90 表示 90% 的帧耗时不超过该值。UI 和 raster 是独立的流水线阶段。

| 场景 | 原版 raster P50 | 新版 raster P50 | 原版 raster P90 | 新版 raster P90 | 原版 UI P90 | 新版 UI P90 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 书架滚动 | 1.994 | 1.959 | 2.463 | 2.336 | 0.481 | 0.767 |
| PDF 滚动 | 3.667 | 3.085 | 4.125 | 4.195 | 5.343 | 1.758 |
| 工具坞拖动 | 4.118 | 3.991 | 5.579 | 5.349 | 0.735 | 1.166 |
| 开合菜单 | 4.475 | 4.494 | 5.244 | 5.549 | 0.907 | 1.114 |
| 展开与收起搜索 | 5.776 | 4.821 | 6.987 | 5.684 | 1.381 | 1.631 |

这次对照中，搜索、工具拖动和书架的 raster P90 下降。PDF 滚动的 UI P90 下降 3.585 ms，raster P90 增加 0.070 ms。菜单的 raster P90 增加 0.305 ms。其余四个场景的 UI P90 有不同程度上升。这是一组实际样本，全场景零回退仍待复测。两版在阅读器静止 10 秒内均记录到 0 个 Flutter 帧，期间约 9 秒的进程 CPU 采样分别为单核 0.00% 和 0.17%。[原始基线](../build/deliveries/2026-12-01-glass/validation/before/timings.json) · [最终版原始数据](../build/deliveries/2026-12-01-glass/validation/after/timings.json)

第二轮交换启动顺序，先测最终版再测原版。书架、工具拖动和搜索的 raster P90 在两轮中均下降。搜索展开与收起下降约 19% 至 21%。PDF 滚动的 raster P50 在两轮中均下降，但 P90 分别增加 0.070 ms 和 0.168 ms。菜单的两轮 raster P90 一升一降。阅读器静止 10 秒时，第二轮两版也均记录到 0 个 Flutter 帧。[交换顺序的原版数据](../build/deliveries/2026-12-01-glass/validation/repeat/before.json) · [交换顺序的最终版数据](../build/deliveries/2026-12-01-glass/validation/repeat/after.json)

| 场景 | 第二轮原版 raster P90 | 第二轮新版 raster P90 | 第二轮原版 UI P90 | 第二轮新版 UI P90 |
| --- | ---: | ---: | ---: | ---: |
| 书架滚动 | 3.049 | 2.336 | 0.588 | 0.712 |
| PDF 滚动 | 4.340 | 4.508 | 5.706 | 1.898 |
| 工具坞拖动 | 5.933 | 5.670 | 0.819 | 1.170 |
| 开合菜单 | 6.046 | 5.795 | 1.004 | 1.185 |
| 展开与收起搜索 | 7.889 | 6.208 | 1.558 | 1.819 |

## 画质、资源与交互验证

- Windows 最终实现连续运行 600 秒，测试程序完成 604 次菜单开合。测试宿主只改变自己的窗口尺寸，记录到至少 3,600 次尺寸调整请求。程序正常退出，期间持续产生交互进度，日志中 GPU 设备丢失、EGL 上下文丢失和致命错误计数均为 0。日志另有 1 条 Impeller 透明度验证提示，以及 21,708 条 Windows 无障碍桥接层 AXTree 告警；改造前的普通对照运行也记录了 AXTree 告警。透明度提示和读屏行为需单独跟进。[耐久测试记录](../build/deliveries/2026-12-01-glass/validation/windows-stability.json)
- Windows 原生 Impeller 测试通过放大取样和上下方向检查。上部读取到 RGB (225, 36, 24)，下部为 (25, 56, 190)。在黑白交界启用 12 dp 磨砂时，距边缘左右 5 像素的灰度分别是 85、179，过渡带相邻像素的最大灰度差为 10。这项检查用于捕捉低分辨率采样的方格和模糊半径错误。[像素数据](../build/deliveries/2026-12-01-glass/validation/after/optics.json) · [钢笔状态](../build/deliveries/2026-12-01-glass/validation/after/reader-pen.png) · [深色界面](../build/deliveries/2026-12-01-glass/validation/after/reader-dark.png)
- 组件测试验证分开的玻璃共用一次捕获、缩放或位移后的取样、背景重绘后的更新、叠层读取和半透明祖先。固定背景下，菜单打开的新增捕获为 1 至 2 次，关闭不超过 2 次。第三方绘制层无法重放时，局部回到合成器磨砂。测试也检查了移除控件后宿主持有的捕获图像数恢复，以及三枚工具图标经过选中中点时的连续填充。[玻璃测试](../test/glass_capture_test.dart) · [图标测试](../test/tool_glyph_test.dart)
- 当前记录了宿主捕获和 Flutter 帧耗时。硬件的 GPU render pass 和 saveLayer 总数尚未采集。
- `flutter analyze --no-pub` 无告警。默认测试后端通过 31 项，跳过仅适用于折射后端的像素断言。显式启用 Impeller 后 32 项全部通过。原生 Windows profile 另行验证了像素结果。[默认后端日志](../build/deliveries/2026-12-01-glass/validation/flutter-test.txt) · [Impeller 日志](../build/deliveries/2026-12-01-glass/validation/flutter-test-impeller.txt)

## Android 与构建物

已构建并验证正式应用包的结构、签名、PDFium 和着色器资源。独立性能包的应用 ID 为 `com.luminapdf.glassbench.local`，会顺序测量改造前后两个版本，在应用自己的外部文件目录下生成 `glass-before` 和 `glass-after`。两个 Android 包均使用本地开发测试签名，Flutter 应用代码的目标 ABI 是 arm64-v8a。

本轮连接的 vivo V2436A 在系统安装确认阶段返回 `INSTALL_FAILED_ABORTED`。Android Vulkan 和 GLES 真机的画质、帧耗时及稳定性仍待验证。[安装包身份](../build/deliveries/2026-12-01-glass/validation/packages.json) · [交付文件哈希](../build/deliveries/2026-12-01-glass/SHA256SUMS.txt)

## 本地复现

```powershell
flutter analyze --no-pub
flutter test --no-pub
flutter test --enable-impeller --no-pub
flutter run --profile -d windows -t lib/dev/glass_profile.dart
```

测试程序在 Windows 测试可执行文件旁的 `glass-profile` 目录中写入帧耗时与画面，在 Android 写入应用私有的外部文件目录。

本地归档保留了改造前的 Dart 源码、着色器、依赖清单与测试，方便重建基线。Windows 发布构建和耐久测试使用的业务源码与工作区逐文件校验一致。[基线源码快照](../build/deliveries/2026-12-01-glass/validation/before-sources.zip) · [最终源码指纹](../build/deliveries/2026-12-01-glass/validation/source.json)
