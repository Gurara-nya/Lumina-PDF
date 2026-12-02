# 阅读器交互与开档验证

2026-12-01 至 2026-12-02。本次更新基于 Lumina 现有的 Flutter 组件与着色器。Windows 和 Android 的本地发布包位于 `build/deliveries/2026-12-01-reader-fold/`。此前的 `2026-12-01-glass` 交付目录保留了上一版。

## 按钮、标题与转场

- 搜索与书签、撤销与重做等连体按钮共用一套按压变换。玻璃、图标、角标和点击区域一起缩放、一起偏移。各个位置仍分别执行自己的动作，键盘与读屏也能激活每个动作。
- 菜单从触发按钮在屏幕上的实际轮廓展开。收回时读取按钮当前位置。中途反向使用上一帧已绘制的轮廓作为起点。搜索区整个行程只绘制一颗胶囊和一个搜索图标，收起时精确落回原尺寸。测试同时检查轮廓数量、边界和反向连续性。[菜单开合实录](../build/deliveries/2026-12-01-reader-fold/preview/menu.webp) · [搜索框实录](../build/deliveries/2026-12-01-reader-fold/preview/search.webp)
- 页面面板提供上一页、下一页和数字跳转。`Ctrl+G` 可直达页码，`Alt+←/→` 可返回或前进到手动跳转的位置。搜索计数在窄屏打开结果列表，在展开的折叠屏显示于副屏。
- 顶部保持单排。短标题静止，放不下的标题先停留，再按约 36 dp/s 向另一端移动。关闭系统动画时保留静态文本。未写入、已保存、正在写入、失败分别用琥珀色、绿色、强调色和错误色提示，悬停、长按或读屏可查看完整状态。点击标题可跳页。
- 打开时，纸面从书架卡片位置展开，PDF 保持最终布局尺寸。正文逐步显现，标题和批注工具独立淡入。切换文档时，旧文档持续绘制至新文档接上；快速连点书架或面板标签时，从当下位置退场。[打开 PDF 实录](../build/deliveries/2026-12-01-reader-fold/preview/opening.webp) · [切换文档实录](../build/deliveries/2026-12-01-reader-fold/preview/tabs.webp)

## 折叠屏与窄窗口

布局使用系统报告的 `displayFeatures`。有实体铰链或半折折痕时分区，平展且不遮挡内容的折痕使用连续画布。书架可与批注汇总并排；阅读时，左右分区分别显示 PDF 和文档导航，上下半折将导航与工具坞放在下半屏。菜单、提示与对话框按发起位置选择分区。

已覆盖 Windows 和 Android 指标下 210 至 768 dp 宽度、三份已打开文档、长标题、五位数总页数和最高 2 倍文字缩放。测试检查未写入提示只以色点出现、完整含义仍可访问、控件未溢出。姿态切换保留当前阅读器和工具；已经打开的手机面板会迁移到展开后的副屏。原本适合屏宽的连续阅读页面会适配新宽度，主动放大的内容保留阅读点。[布局与交互测试](../test/reader_layout_test.dart) · [折叠双栏](../build/deliveries/2026-12-01-reader-fold/validation/windows-after/book-posture.png) · [上下半折](../build/deliveries/2026-12-01-reader-fold/validation/windows-after/tabletop-posture.png)

## 打开 PDF

新标签先登记，再并行读取批注旁车文件和准备渲染副本。大文件的读取、解析和临时副本写入在工作 isolate 中完成；扫描批注和剥离自有批注复用已解析的交叉引用表。重复打开同一待处理文件共用一次准备任务，提前关掉标签会回收迟到的副本。Android 入场期间复用静止书架的像素，结束或反向时释放快照。关闭的缩略图侧栏不会抢先创建页面视图；目录和文本标记索引按需读取。Android 的 VIEW 和 SEND 文件流在后台导入，同名来源以内容和来源身份区分。测试在同一台独立模拟器中用两个不同 PDF 核对了导入后的字节哈希。[开档竞态测试](../test/document_open_test.dart) · [Android 文件导入记录](../build/deliveries/2026-12-01-reader-fold/validation/android-provider.json)

性能测试使用实际 Flutter profile 程序。每种样本关闭并重新打开三次，记录前 900 ms 的 Flutter 帧，文档绘制结束晚于该窗口时延长记录。文本样本为 24 页；图文样本为 160 页、12,307,731 字节。下表取三次开档的中位数，单位均为 ms。

- **首屏绘完**以 pdfrx 确认当前可见页面实际绘出最终图像为准。
- **正文呈现**还要求视口至少展开到目标尺寸的 90%，页面与遮罩的合成可见度至少为 70%。这是程序测量阈值。
- **光栅 P90**是单次开档窗口中 90% 的已提交帧低于的光栅耗时。总帧数会随动画时长和静止时间变化。同时保留超过 16.67 ms 的实际帧数。实录在计时完成后另行截取，不能用动图的帧间隔推算应用帧率。

| 平台与样本 | 文件准备 旧→新 | 首屏绘完 旧→新 | 正文呈现 旧→新 | 光栅 P90 旧→新 | 超 16.67 ms 帧，三次合计 旧→新 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Windows · 24 页文字 | 3.54 → 2.73 | 80.19 → 74.15 | 216.53 → 144.41 | 15.02 → 7.26 | 5 → 1 |
| Windows · 160 页图文 | 39.03 → 12.70 | 143.57 → 83.45 | 211.03 → 150.26 | 15.35 → 7.49 | 6 → 1 |
| Android 模拟器 · 24 页文字 | 8.24 → 3.68 | 245.86 → 201.67 | 246.23 → 250.13 | 13.36 → 20.01 | 4 → 6 |
| Android 模拟器 · 160 页图文 | 78.84 → 31.52 | 411.41 → 308.80 | 411.88 → 313.45 | 15.96 → 16.44 | 7 → 7 |

Windows 的 160 页样本正文呈现从 211 ms 缩短至 150 ms，光栅 P90 从 15.35 ms 降至 7.49 ms。Android 模拟器的同一份文件从 412 ms 缩短至 313 ms，三次开档中超过 16.67 ms 的帧仍为 7 帧。模拟器上的轻文档呈现时间接近，光栅 P90 有回升，因此手机端尚不能认定为全面消除掉帧。

Windows 使用本机 Impeller。Android 使用 API 34 x86_64 模拟器、OpenGLES、720 × 1600 像素和 320 dpi；另外以 1680 × 1500 像素运行同一 APK 并注入折叠特性。Android 数据适用于此次模拟环境。物理铰链事件、厂商 GPU 与真实 120 Hz 设备仍待验证。[Windows 基线](../build/deliveries/2026-12-01-reader-fold/validation/windows-before/results.json) · [Windows 更新版](../build/deliveries/2026-12-01-reader-fold/validation/windows-after/results.json) · [Android 基线](../build/deliveries/2026-12-01-reader-fold/validation/android-before/results.json) · [Android 更新版](../build/deliveries/2026-12-01-reader-fold/validation/android-after/results.json)

默认渲染后端通过 50 项测试，跳过一项仅适用于 Impeller 的折射像素断言。启用 Impeller 后 51 项全部通过，静态分析无告警。本次发布包已核对归档、PDFium、Flutter 着色器和源文件指纹，Android ARM64 包以本地测试证书签名。[默认测试](../build/deliveries/2026-12-01-reader-fold/validation/flutter-test-default.txt) · [Impeller 测试](../build/deliveries/2026-12-01-reader-fold/validation/flutter-test-impeller.txt) · [文件校验值](../build/deliveries/2026-12-01-reader-fold/SHA256SUMS.txt)

## 本地复现

```powershell
flutter analyze --no-pub
flutter test --no-pub
flutter test --enable-impeller --no-pub
flutter run --profile -d windows -t lib/dev/glass_profile.dart --dart-define=LUMINA_PROFILE_OPEN=true --dart-define=LUMINA_LAYOUT_PREVIEW=true
```

使用 `LUMINA_LAYOUT_PREVIEW` 会额外输出实际阅读器截图。Windows 还会记录菜单、搜索框、文档打开和切换的连续画面。开发测试入口生成自己的临时文档和书架。正式程序使用正常入口 `lib/main.dart`。

