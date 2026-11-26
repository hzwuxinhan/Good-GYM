# iPhone 人体检测与训练提点对齐

模型源自仓内 `models/yolox_nano_8xb8-300e_humanart-40f6f0d0.onnx`，SHA-256 为 `1450966de24902b18aada1a78913d7efd8fc8dcd51bd4d0d5591476bd4a38821`。iOS 包内的 [YOLOXNano.mlpackage](../ios/GoodGym/Models/YOLOXNano.mlpackage) 保留这组检测权重与边界框解码。预处理标识为 `yolox_bgr416_top_left_v1`，人物筛选标识为 `coco_person_score030_nms065_top100_v2`。

## 输入、输出和人数

1. 输入画面竖直、保持原始左右方向。设宽高为 W、H，缩放比 r = min(416/W, 416/H)。双线性缩放到 floor(W × r)、floor(H × r)，按字节取整，从 416 × 416 画布左上角铺入。右侧和下侧补 114。输入张量 `image` 形状为 [1, 3, 416, 416]，Float32，按蓝、绿、红排列，保持 0 到 255。
2. `boxes` 形状为 [3549, 4]，每行是画布上的浮点像素坐标 x1、y1、x2、y2。`scores` 形状为 [3549, 80]，元素为类别概率与前景概率的乘积。两者均为 Float32。原始 ONNX 将非极大值抑制（NMS）嵌入在输出层；Core ML 暴露抑制前的候选，Swift 负责筛选。
3. 在最终分数严格大于 0.30 的候选中逐类别按分数降序做 NMS，只抑制连续坐标面积交并比大于 0.65 的重叠框，不对边长加 1。每类至多保留 200 个，对所有类别合并排序取前 100 个，再取 COCO 的 person 类（索引 0）。ONNX 内部使用 0.01 的 NMS 预筛阈值；只需最终高于 0.30 的框时，提前剔除低分等价。分数恰好相同或紧贴阈值的情况仍应随原生硬件对齐检查。
4. 坐标除以 r 即为原图像素。扩展为姿态模型所需的人体裁剪时，保留框越过原图边缘的部分并对越界像素补零。离线提点仅采纳唯一可见的人，零人和多人作为不可判断帧。[训练提点](extract.py) · [人物筛选参考实现](detector.py)

旧版 CFRep 提点使用 rtmlib 包装器，从带 NMS 的本仓 ONNX 输出只取 `dets` 并按分数筛选，漏掉了 `labels`。新版缓存记录检测器 SHA、预处理和类别筛选标识。旧结果和新结果各自保留其数据来源。部署时应核对模型记录的人体检测版本，检测降级时暂停依赖该检测器验证过的动作语音。

## 导出与数值验证

Python 3.12、coremltools 9.0 和 ONNX 1.20.1 可在 Linux 上导出 iOS 17 的 FP32 ML Program。目标文件名需指向尚未创建的包。

```bash
python -m pip install 'coremltools==9.0' 'onnx==1.20.1' numpy
python ml/export_detector.py \
  --detector models/yolox_nano_8xb8-300e_humanart-40f6f0d0.onnx \
  --output output/YOLOXNano.mlpackage
```

在 Linux 上，重新加载了导出包的 MIL 运算和外部权重，用 NumPy 逐层计算，与原始 ONNX Runtime 比较。使用全 114 的画布以及 CFRep 原始录像中的两个完整画面。

| 输入画面 | 输入人物框筛选后的数量（两端相同） | 全部候选框坐标最大绝对差（416 画布像素） | 全部类别分数最大绝对差 | 选中人框坐标最大绝对差（像素） |
| --- | ---: | ---: | ---: | ---: |
| 全 114 画布 | 0 | 0.002305 | 0.000000068 | 无人框 |
| squat_side_m1_12_0，第 0 帧 | 1 | 0.002472 | 0.000001833 | 0.000016 |
| squat_side_m32_9_3，第 120 帧 | 2 | 0.001679 | 0.000001565 | 0.000031 |

原生 Core ML CPU 对照在安装 Xcode 的 Mac 上执行。此命令使用完全相同的输入分别运行两套网络，比较全部 3,549 个框、80 类分数以及 NMS 后的人框。将 `FRAME_FILES` 换成若干实际照片路径，覆盖无人、单人、多人、低光和部分出画等条件。

```bash
python -m pip install onnxruntime opencv-python-headless
python ml/export_detector.py \
  --detector models/yolox_nano_8xb8-300e_humanart-40f6f0d0.onnx \
  --output output/apple-check/YOLOXNano.mlpackage \
  --apple-verify-images "${FRAME_FILES[@]}"
python -m unittest discover -s ml -p test_detector.py -v
```

手机摄像头像素方向、镜像、缩放与实际持续推理耗时仍需用目标 iPhone 核对。模型输出的一个人体框仅提供 RTMPose 的裁剪范围；动作偏差和播报由各自通过验证的训练结果控制。
