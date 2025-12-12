# Good GYM - React Native (Expo) Port

这是将原始 Good-GYM Python/Qt 项目迁移到 React Native（Expo）以便在 iOS 上运行的起始工程。

主要说明：
- 使用 Expo 管理工作流，便于直接在 iOS 模拟器或真实设备上运行。
- 包含核心屏幕（Home、Workout、Stats、Settings），本地数据持久化（AsyncStorage），以及姿态处理的占位模块。

快速开始：

```bash
cd rn_app
npm install
# 启动 Metro bundler
npm start
# 或直接打开 iOS 模拟器
npm run ios
```

后续：需要将模型（ONNX）转为 CoreML/TFLite 并用原生模块或现有 RN 插件集成以实现实时姿态估计。

模型转换（ONNX -> CoreML）示例：

1. 在 macOS 环境安装依赖：

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install coremltools onnx
```

2. 使用仓库中脚本进行转换（会把生成的 .mlmodel 放到 `rn_app/ios/Models`）：

```bash
cd rn_app
./tools/convert_models.sh
```

注意：`coremltools` 需要 macOS。生成 `.mlmodel` 后，把模型文件添加到 Xcode 项目，并按 `rn_app/ios/README.md` 中说明配置。
