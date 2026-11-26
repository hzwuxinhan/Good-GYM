# Good-GYM iOS AI 健身教练技术规划

本方案从 Good-GYM 开源桌面代码、动作配置和 ONNX 权重出发，独立设计 iOS 客户端、端侧模型和云服务。建议采用 **SwiftUI + AVFoundation + Vision 2D + 自训 Core ML 时序模型**。摄像头、骨架、计数、纠正和组记录在 iPhone 上完成。云端把用户允许使用的训练事实转成解释、对话和待确认的计划调整。用户体验与竞品依据见 [产品规划](ios-ai-coach-product.zh-CN.md)。

## 1. 开源项目提供了什么

2026-11-26 已将工作区和 GitHub fork 的 `master` 从 `4dffac8` 快进 10 个提交到 `ec0b2ab`。重新读取两个远端，提交号均为 `ec0b2abcbf79a9ea53853313e1a2f05911f5c18b`。以下仓库结论对应这个版本。[上游快照](https://github.com/yo-WASSUP/Good-GYM/tree/ec0b2abcbf79a9ea53853313e1a2f05911f5c18b) · [fork 快照](https://github.com/hzwuxinhan/Good-GYM/tree/ec0b2abcbf79a9ea53853313e1a2f05911f5c18b)

| 实际读到或运行的内容 | 对新产品的意义 |
| --- | --- |
| 桌面入口为 Python / PyQt5。视频使用 OpenCV，rtmlib 通过 ONNX Runtime 运行。在本地权重齐全的路径上，代码明确加载 416×416 的 YOLOX-nano 人体检测器及一种 RTMPose，取第一个人，使用 COCO 17 点。视频显示和姿态推理可按不同频率更新，姿态缓存间隔配置为 1/20 秒。 | 保留人体定位、骨架、动作逻辑分层。在多人健身房锁定训练者，保留各点置信度，给丢帧和重新入镜定义行为。桌面节流值只代表配置。[入口](../run.py) · [姿态处理](../core/rtmpose_processor.py) · [画面更新](../app/video_processor.py) |
| 三个 RTMPose ONNX 文件实测约 12.73、20.88、51.81 MiB（t/s/m），检测器为 3.55 MiB。在 Linux CPU 上给 t 模型输入一张全零张量 `[1,3,256,192]`，实际得到 `simcc_x[1,17,384]` 和 `simcc_y[1,17,512]`。 | 两路输出分别编码横、纵坐标分布，需按 SimCC 解码、恢复裁剪和缩放后的原图坐标。这次冒烟测试验证了模型接口，手机速度和真人精度仍需测量。[仓库权重](../models/) · [rtmlib 解码实现](https://github.com/Tau-J/rtmlib/blob/main/rtmlib/tools/pose_estimation/rtmpose.py) |
| `exercises.json` 定义 11 个动作的双侧三点、升降阈值和计数方向等。深蹲的下、上阈值为 110° 和 160°。计数器默认用 5 个样本平滑，最小计数间隔 0.5 秒。用合成骨架做深蹲，膝角从 170° 变为 95°，停在底部时计数已从 0 变为 1。 | 这些规则适合做分段、弱标签和回归对照。产品计数器需逐动作定义完整周期、半程、左右单侧、静态保持和何时确认一次。计数与质量分别评估。[动作定义](../data/exercises.json) · [计数器](../exercise_counters.py) |
| `workout_history.json` 是 48 个日期的动作次数汇总，`workout_goals.json` 保存日目标和周目标。检视该提交的文件树，未发现带逐次动作边界、机位和教练纠错标签的训练视频或骨架序列。 | 这三份数据可以启动动作目录、计数基线与统计测试。监督微调动作质量需要额外的带标注序列。示例日期和目标只作为开发夹具。[数据目录](../data/) · [统计实现](../core/workout_tracker.py) |

开源仓库的 MIT 许可要求保留版权与许可文本。随仓权重另按来源管理。rtmlib 把同系列 YOLOX-nano 的训练源列为 HumanArt 和 COCO，HumanArt 对原始数据发布的是非商业使用条款。产品分发具体权重的权利需独立确认。采用系统 Vision 的默认产品路线可以独立完成端侧测评和发版。[项目许可](../LICENSE) · [rtmlib 模型表](https://github.com/Tau-J/rtmlib#model-zoo) · [HumanArt 使用条款](https://github.com/IDEA-Research/HumanArt#dataset-download)

## 2. iPhone 与云的分工

```mermaid
flowchart TD
    A["iPhone 相机"] --> B["本机预览与 Vision 骨架"]
    B --> C["训练者锁定、机位与可见性检查"]
    C --> D["关键点时序、小模型和逐次计数"]
    D --> E["骨架叠加、本地语音与组内提示"]
    D --> F["逐次证据和本地训练日志"]
    G["手记重量、次数、RIR 和用户修订"] --> F
    F --> H["获授权的组摘要与用户问题"]
    H --> I["云端训练规则、知识库和大模型"]
    I --> J["组间解释或计划调整提案"]
    J --> K["用户确认计划变更"]
    K --> F
```

| 组件 | 建议选型与边界 |
| --- | --- |
| 客户端与显示 | iOS 17+、SwiftUI、Swift Concurrency。四个标签页各有导航栈，训练会话持有独立状态。用 `AVCaptureSession`、`AVCaptureVideoDataOutput` 和预览层采集，使用原生图层或 Canvas 画骨架。逐帧像素与关节点留在采集和渲染队列，页面只观察计数、提示及组状态。[AVFoundation 视频输出](https://developer.apple.com/documentation/avfoundation/avcapturevideodataoutput) |
| 姿态骨架 | 推荐 Apple Vision 2D。它提供最多 19 个身体点，映射到明确命名的公共关节子集，记录 Vision request revision。全程单目 RGB 即可。对照路线用随仓 RTMPose-t + 人体检测器和 ONNX Runtime iOS 复现开源结果。两路在相同手机录像、机位及连续训练负载下比较。[Apple Vision 2D](https://developer.apple.com/documentation/vision/detecting-human-body-poses-in-images) · [ONNX Runtime iOS](https://onnxruntime.ai/docs/build/ios.html) |
| 可选姿态方案 | MediaPipe Pose Landmarker 提供 33 点，可单独验证脚跟、脚尖等有价值的特征。Vision 3D 也可用于特定视角实验。每换一种骨架来源都需要重新提取训练特征、校准和盲测。产品以通过验收的引擎与模型配对交付。[MediaPipe iOS](https://ai.google.dev/edge/mediapipe/solutions/vision/pose_landmarker/ios) · [Apple Vision 3D](https://developer.apple.com/documentation/vision/identifying-3d-human-body-poses-in-images) |
| 端侧小模型 | 用 PyTorch 训练轻量因果时序卷积网络（TCN，只看当前和过去的骨架），经 coremltools 导出固定输入的 FP16 ML Program。目标为时序模型 ≤5 MiB。RTMPose 路线可直接用 ONNX Runtime，在真机比较 CPU 和 Core ML Execution Provider 的延迟及耗电。[PyTorch 转 Core ML](https://apple.github.io/coremltools/docs-guides/source/convert-pytorch-workflow.html) · [Core ML Execution Provider](https://onnxruntime.ai/docs/execution-providers/CoreML-ExecutionProvider.html) |
| 语言交互与手表 | 口令使用本机 `AVSpeechSynthesizer` 或预录音频，协调耳机和音乐。按下说话或训练指令使用 Apple Speech，按设备和语言检测端侧识别支持情况，不可用时显示文字按钮。手表使用 HealthKit、WatchConnectivity 和触觉提示，iPhone 独立训练同样可用。[Apple 端侧语音条件](https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportsondevicerecognition) · [Apple 训练会话](https://developer.apple.com/videos/play/wwdc2025/322/) |
| 日志与服务 | 机内采用 SQLite（可用 GRDB）事务写组、次数、证据与待同步事件。云端采用 FastAPI、Pydantic、PostgreSQL。动作知识、规则和话术版本化。中文云模型由服务端适配器接入，北京地域百炼上支持 JSON Schema 的千问模型是候选。上线选择以中文教练评测、实际数据地域、留存条款和报价为准。[百炼结构化输出](https://help.aliyun.com/zh/model-studio/qwen-structured-output) |

选择 Vision 的理由是产品只面向 iOS，系统框架已能输出所需的肩、肘、腕、髋、膝、踝，训练预算可以集中在辨别动作偏差。比较 Vision 和 RTMPose 时，固定受试者、机位、提示集和教练真值，分别用各自产生的特征校准动作判断层。采用对用户最直接的指标做取舍，包括误提醒次数、可用机位覆盖率及持续训练的耗电。

### 在一个 Core ML 模型内同时输出骨架和纠错结果

如果希望沿用 Good-GYM 的 RTMPose，一种可行设计是用 **RTMPose-t + 轻量因果时序卷积网络**。App 定位并跟踪训练者，把当帧的人体裁剪、裁剪变换以及已有的骨架历史传给一次模型调用。模型解码当前 17 个点及其置信度，将连续骨架对齐至一致坐标系，再根据所选动作输出当前阶段、可观察要点的偏差概率和更新后的历史。iOS 17 可由 App 在两次调用间传递历史张量，只为新帧运行一次图像网络。App 负责把骨架映回预览画面，在连续证据充分时播报一条口令，目标换人或采集中断时重置历史。

推荐固定姿态权重，从 FLEX 或 REHAB26 的原始视频用同一版 RTMPose 提点，以逐次偏差标签训练时序网络。REHAB26 自带的 33 点来自 MediaPipe，RTMPose 的 COCO 17 点只有踝点，没有脚跟点，具体偏差需要按实际能看见的关节选择。可用仓内 ONNX 离线提点。打包为单个 Core ML 模型时，从能复现提点结果的 PyTorch 配置和权重导出组合网络，逐项比对两端的坐标、置信度和事件。若确需联合微调姿态网络，从可微特征连接纠错任务，并保留关键点监督以检验定位精度。单模型导出、纠错准确率与目标 iPhone 的持续实时性都待验证。[RTMPose 官方模型库](https://github.com/open-mmlab/mmpose/blob/main/configs/body_2d_keypoint/rtmpose/coco/rtmpose_coco.md) · [Core ML 转换](https://apple.github.io/coremltools/docs-guides/source/convert-pytorch-workflow.html)

### 一帧画面怎样成为一句可信的提示

1. **先保证人和画面对得上。** 相机采集单调时间戳，显式处理前后摄、横竖屏、镜像、裁剪和预览缩放。训练者选定或站入取景框后锁定目标。路人遮挡或两人交叉导致身份不清时暂停判断。推理串行并丢弃过期帧，叠加层使用同一帧的变换。长时间拿不到新点时淡出旧骨架。
2. **把可见性保留下来。** 单点保存坐标、置信度、缺失掩码和时间。角度用等比例图像坐标计算，避免把宽高分别归一后的坐标直接拿来量角。按髋中心平移、躯干尺度归一化，保留左右和视角信息。断点只在经验证的短时范围内插值，较长断点跨越的次数标成不确定。
3. **用计划限定要识别的动作。** 从用户选择的变式取得有效机位、必需关节和计数定义。小模型推断准备、下放、转折、上升及动作事件，状态机跨窗口汇总完整次数、幅度和节奏。静态保持按有效时间累加，交替动作有左右边界。做了另一种动作时暂停并请用户确认。
4. **证据够了才说。** 提示由“该变式允许的要点 + 机位 + 必需关节 + 已校准置信度 + 持续证据 + 个人目标”共同触发。一次说一个要点，同一提示设冷却，动作改善后解除。需要整次观察的问题在完成后反馈。脚踝不足以测足底压力，普通单目画面也不能给出关节受力、疼痛或杠铃重量。
5. **处理采集中断。** 摄像头被拒时进入手记。多人、掉点、机位错误时提示摆机，可数而不可评仅保存次数。进入后台时标记观测缺口。遇到热限频逐步降低预览和推理负载，超过已验收的延迟就暂停纠错。组内语音和所有手记功能可离线使用。

## 3. 用哪些数据训练，训练什么

**动态纠错有三种标注。** 一次深蹲可以有“在这次重复中双膝向内移动”的类别，视频上有“从第几秒起正面能看出这一变化”的区间，教练也可能选择等到下一次下蹲前再提醒。训练数据应分别保存偏差类别、可见区间和提示时刻。Good-GYM 的 11 项动作配置可以提供计数基线，仓内历史是日汇总。以下按本项目的非商业研究用途选取数据。

| 数据集与获取方式 | 作者实际提供的标注 | 在 iPhone 纠错中怎么用 |
| --- | --- | --- |
| **REHAB26-ViewAngles**，Zenodo 公开下载 | 深蹲、右臂侧举、右肩后伸，5 人、3 台同步 iPhone。发布文件记载 1,665 次实际重复，832 次正确、833 次错误。每次有首尾帧、朝向、主要和附加错误，以及逐帧 33 点 MediaPipe 骨架。深蹲标签包括膝向内、脚跟抬起、幅度不足等。 | 可直接用骨架比较哪种机位能分辨哪项偏差。先取 `Segmentation.csv`、`Error_types.csv`、`jointSequences-mediapipe.zip`（686 MB），复核可见时刻或提取 Vision 骨架时再取 RGB（8.4 GB）。首尾帧圈出整次动作，三机位分享同一次重复。[下载及字段](https://zenodo.org/records/23018128) · [作者对偏差的定义](https://arxiv.org/abs/2609.35726) |
| **FLEX**，作者审核研究申请 | 38 人、20 种负重动作、7,500 余条多视角样本。连续重复含手机视角、3D 骨架和肌电。专家把准备、向心和离心阶段的技术要点、具体错误与纠正建议关联起来。 | 用作负重力量训练的主数据源，训练“小模型看出了哪项偏差”，从专家建议整理中文口令。按单机位能否观察筛选标签，例如保留可见的肘部轨迹，肌肉激活不作为手机必答项。公开论文给出结构，逐错误时间边界的覆盖需在取得原始标注后核实。[论文与标注方法](https://arxiv.org/html/2506.03198v2) · [研究申请](https://github.com/xinchen03/FLEX_AQA_Dataset#dataset-access-procedure) |
| **Qualcomm QEVD FIT-COACH**，官网提供训练包和独立基准包 | 149 段结构化连续训练，每段 4–6 个动作，另有 74 段测试视频。训练包的 `feedbacks_long_range.json` 含反馈文本、反馈时刻、逐帧时间戳文件路径和换动作标记。论文描述了偏差清晰后提醒、开始纠正后再确认的反馈设计。 | 分别学习何时提醒、何时确认改善。把反馈和视频的 Unix 时间换到同一条相对时间轴，区分纠正、确认、鼓励、计数和转场。无人提示的时段标“未知”。[下载](https://www.qualcomm.com/developer/software/qevd-dataset/downloads) · [规模](https://www.qualcomm.com/developer/software/qevd-dataset) · [标注格式](https://www.qualcomm.com/content/dam/qcomm-martech/dm-assets/documents/QSC-QEVD-FIT-COACH-Dataset-Download-Instructions.pdf) · [论文](https://arxiv.org/abs/2407.08101) |
| **FitAQA**，Hugging Face 公开标注 | `temporal_grounding/test` 的 243 段单动作视频对应 388 条定位任务、526 段人工标注的错误区间。字段包含具体偏差描述和一个或多个以秒表示的起止区间。 | 留出检验“报对了错误，也报在对的时间”。发布包仅含标注和重建脚本，视频需从对应的 QEVD 来源获取。训练前按原始长视频排除与测试片段同源的数据，记录实际成功配对的片段数。[数据卡、标注与重建方法](https://huggingface.co/datasets/Kelly0510/FitAQA) |
| **EgoExo-Fitness**，公开标注样例，完整数据需申请 | 有动作及子阶段边界、逐项技术要点判断和教练评语。公开样例 `ThEnUZ_action_1` 是跪姿俯卧撑，教练标出背部未保持平直，并指出下降幅度不足。第 241–691 帧是整段动作。 | 可从第三人称画面训练“哪条要点需要调整”，从评语提取口令。若需要精确的背部变化起点，应在相应视角上补标。作者列出提取帧等数据的获取方式，原始视频需另行联系。[原始标注样例与获取说明](https://github.com/iSEE-Laboratory/EgoExo-Fitness/blob/main/Raw_annotations/README.md) |

两套开源模型可以直接用作研究对照。高通 **FitCoach** 提供基于 7B 语言模型的流式推理代码和权重，可以回放视频比较提示时机。**EC3D** 提供 4 人的深蹲、弓步和平板支撑骨架、图卷积网络及预训练权重，模型从一段 3D 骨架识别错误并生成建议的 3D 轨迹，适合验证“本人骨架与建议骨架叠加”的交互。端侧模型仍需在单目输入、连续帧和目标设备上独立测量误报与延迟。[FitCoach 代码与权重](https://github.com/Qualcomm-AI-research/FitCoach) · [EC3D 数据和模型](https://github.com/Jacoo-Zhao/3D-Pose-Based-Feedback-For-Physical-Exercises) · [EC3D 作者演示](https://senakicir.github.io/projects/exercise_feedback.html)

其他数据按任务补充。**Fitness-AQA**（与上表的 FitAQA 是两个项目）有杠铃后蹲、划船、推举的教练偏差标签，适合核验这三个动作。Mendeley 七动作手机数据的 good/bad 是视频级标签，可用作粗分类对照。Fit3D / AIFit 提供多视角几何与动作参考。需要更多独立受试者、遮挡、真实健身房或用户纠正后的动作时，使用定向采集的 iPhone 连续录像补齐。[Fitness-AQA](https://github.com/ParitoshParmar/Fitness-AQA) · [Mendeley 手机数据](https://data.mendeley.com/datasets/kgbb3yn47p/3) · [AIFit 论文](https://openaccess.thecvf.com/content/CVPR2021/html/Fieraru_AIFit_Automatic_3D_Human-Interpretable_Feedback_Models_for_Fitness_Training_CVPR_2021_paper.html)

**怎么做成可复现的深蹲实验。** 用 REHAB26 的骨架、每次重复边界和错误码训练按次分类基线，按参与者轮流留一人测试，三个同步机位始终随同一次重复一起划分。请两位教练只看目标机位，给部分连续组补出“最早可看出偏差”“恢复到目标范围”以及“本机位看不清”。例如下放开始时就判断“深度不足”会过早，须看到动作到达最低点并开始起身，再对照该变式和训练者选择的幅度。模型回放时逐帧向前，只允许使用当时已看到的帧。反馈效果另外用带提示的连续训练验证，比较接下来可评估的重复有没有改善。

回放按独立受试者统计每类错误的事件精确率、召回率和每组误报数。以人工确认的最早可见时刻为零点，分别报告提前误报和首次正确提示的延迟。对有区间的样本再算预测与人工区间的时间交并比。每个指标同时报告机位、可判断的重复数及总重复数。

**标注的最小单位是一条可从一个机位观察到的事件。** 每条保存匿名参与者、连续会话、组、动作与变式、器械、机位、阶段起止、逐次边界、可见关节、偏差类别、严重程度、是否可判断、证据区间及允许的提示。正常变化、主动选择的浅蹲或不同节奏分别标注。两位教练独立标关键样本，第三人裁决分歧并更新判例手册。容易混淆的项目保留“不确定”。在低负重、可控的动作中采集自然偏差，避免为凑标签安排危险负重。

**采集按动作、机位、提示分别预算。** 举例，60 人每人完成同一机位的 2 组 × 8 次，约有 960 次，独立参与者仍是 60 人。用小批双标估计可判比例和稀有偏差率，再反推招募量、教练工时和各单元的缺口。训练、验证、盲测按人隔离，同组多机位和滑窗归入同一集合。另留全新场地、机型和光线条件。发布精确率用自然发生率的样本估计，刻意收集的难例单独报告。

**材料如何交接。** 公开数据可以承担管线开发与基线训练。已有研究数据提供工作区可读目录，保留发布方的视频、标注和编号。有自己拍摄的素材时，保留获同意的连续整组视频，附匿名人员及场次编号、动作变式和机位。只拍了一段或只有视频也可以先用来校对画面和标注口径。教练可复制[标注样表](form-correction-labels.example.csv)，每行记录从该机位评价一次重复的一项要点。表内文件名、人员和时间均为虚构示例。

样表用视频开头为零秒。`present` 表示看到了这项偏差，`absent` 表示画面足以判断且未见该偏差，`unobservable` 表示这个机位或遮挡使判断无法成立。发生时填首次清楚可见的秒数 `first_visible_s`，实际看到恢复时才填 `recovered_s`。录像中真实发生过提示才填 `actual_cue_s`。只有逐次标签的样本可留空时间字段，用于逐次训练；未审阅的要点不填行。本样表可作为教练标注的起点。

**训练与部署流程**

1. 将授权录像按实际发布的 Vision 版本在 Apple 设备上离线提点，和真机实时导出比对。同批视频也可提 RTMPose 骨架做对照。保存姿态引擎、关节映射、镜像变换、时间基准和特征版本。
2. 用项目规则生成计数基线。可在无标签骨架上预训练时序特征，与随机初始化的同一轻量模型比较。整次只有偏差类别时，把窗口预测汇总到该次重复后计算损失。有人工错误区间时才直接训练窗口定位。用 QEVD 的纠正类反馈时刻另行校准提示策略，留出的 FitAQA 测试标签仅用于评价。
3. 模型以约 15 Hz、32 个历史采样点（约 2.1 秒）为一个示例窗口。输入包括归一化关节、掩码、速度、关节角、时间间隔，以及动作和机位。多头输出阶段、逐项偏差和可评估性，完整动作时长由跨窗口状态机维护。分类损失屏蔽不可见标签，按动作和类别处理长尾，单独校准阈值。
4. 用同一批未参与训练的张量比较 PyTorch 与 Core ML 的逐头数值、事件时间和最终提示。只有在真机稳定性合格且节电或减包确有收益时采用量化。若缺的是关键点定位精度，另行收集人体关节点真值评估姿态引擎。通用骨架模型的 ONNX 推理权重本身没有教练标签。
5. 发布包绑定姿态引擎版本、骨架定义、TCN、动作规则和话术，保留签名、兼容范围、上个可用版本及逐提示关闭开关。放宽一个机位或新增一种纠错，需有该项独立盲测记录。App 的正常训练和用户选择的数据捐赠使用独立授权。

## 4. 云端怎样像教练一样交流

手机只在获授权后发送动作 ID、变式、机位、组/次 ID、可评估覆盖率、置信度通过门槛的事实、用户输入的负荷与 RIR、选中的历史以及问题。原始相机帧在内存处理。可选的骨架回看只保存在本机。组中播报走本地路径，组间提问和课后总结才需要云响应。

以产品规划的第 2 组深蹲为例，上传的某条可引用证据形如下面的样例。目标节奏来自该次训练计划。

```json
{
  "evidence_id": "S2-R6",
  "exercise_id": "squat",
  "variant": "goblet",
  "view": "side",
  "rep": 6,
  "metric": "descent_seconds",
  "observed": 1.1,
  "target": 2.0,
  "tolerance": 0.3,
  "observable": true,
  "source": "device"
}
```

- **可用知识。** 服务端通过受限工具读本人的已授权组摘要、计划版本、可用器械和教练审核过的动作说明。库中每条要点带动作变式、适用前提、资料来源、审核人和版本。训练规则服务生成可选的维持、加减重或替代动作及允许区间。
- **对话契约。** 模型可询问主观感受、解释当前证据、比较历史，或给出一个计划提案。结构化返回简短答复、引用的证据或知识条目、建议和有效期。服务端核实引用、数值、动作、建议区间和用户权限后，才交给 UI 与 TTS。涉及训练重量的修改需由用户确认并匹配原计划版本。[千问结构化输出](https://help.aliyun.com/zh/model-studio/qwen-structured-output) · [工具调用](https://help.aliyun.com/zh/model-studio/qwen-function-calling)
- **教练口吻。** 有两条下放过快的证据时可以说“第 6、7 次下得比你选的节奏快。刚才做完，你感觉还能做几次？” 用户说出疼痛时优先响应不适并暂停该动作。看不到的关节就说明缺哪项证据，不能从“动作慢”推断疲劳或诊断损伤。
- **失败与费用。** 请求带会话、组、版本和有效期。用户进入下一组后，晚到的声音不打断训练。超时、断网或结构校验失败时，直接显示本地证据摘要。预算按“每周训练数 × 每次需要解释的组数或提问数 × 单次输入输出 token 成本”估算，复用组摘要并单列复盘调用。逐帧推理的成本由设备承担。

## 5. 训练日志、同步与隐私

| 实体或接口 | 数据与一致性 |
| --- | --- |
| 目录与计划 | `ExerciseVariant` 记录器械、动作、计量口径、可用机位及已验证提示。`PlanVersion` 和 `PlannedSet` 保存目标次数、负重、节奏和休息。某次训练引用开始时的计划版本。 |
| 实做与观测 | `WorkoutSession → ExerciseBlock → Set → Rep`。组存实际重量、单位、时长、RPE/RIR、来源和时区。逐次观测含相对时间、覆盖率、证据 ID、模型版本和提示结果。人工修订保留修订前观测。手记和静态保持也能单独成立。 |
| 写入与恢复 | 每次确认组时，在一个 SQLite 事务中写组、证据及 outbox。客户端生成 UUID，服务端按用户与事件 ID 幂等，带版本更新。重试与手表乱序到达仅落一次。冲突保留人工确认的值和修订记录。崩溃后恢复最近一次提交的组以及进行中的训练草稿。 |
| 计划与报告 | 后端可提供 `/sync`、`/coach/turn`、`/plans/{id}/proposals` 和确认接口。按具体动作的计量口径算容量、个人纪录和趋势，允许用户导出 CSV/JSON。删除日志会重算聚合并传播删除标记。公开仓库的日汇总若被导入，只以“日次数汇总”展示。 |
| HealthKit 与手表 | 按项目申请读写权限。对外写训练类型、时间等可核实的摘要，内部留组次明细。手机与手表共享 session UUID，指定一端创建 HealthKit workout，另一端镜像或补录。iOS 17 基线可保存完成的 workout。手机实时 workout session 按系统版本启用。[HKWorkoutBuilder](https://developer.apple.com/documentation/healthkit/hkworkoutbuilder) · [WWDC 训练会话](https://developer.apple.com/videos/play/wwdc2025/322/) |

按中国大陆中文服务设计。相机、麦克风、HealthKit、账户同步、第三方 AI 和训练捐赠分别在使用时说明目的和数据范围。手机数据库启用系统文件保护，令牌存入 Keychain。服务端做用户隔离、传输与存储加密、访问审计和删除传播。第三方 AI 明示接收方并取得同意，敏感个人信息按适用条款单独同意、最少留存。默认遥测只收性能、版本和错误码，排除视频、语音原文与健康明细。个人健康信息遵守 Apple 对 iCloud 存储的限制，账户服务按配置的地域及供应商协议处理授权摘要。[Apple App Review 5.1.2 / 5.1.3](https://developer.apple.com/app-store/review/guidelines/) · [个人信息保护法](https://www.miit.gov.cn/jgsj/zfs/fl/art/2022/art_515a4b20c12f430eab54bb4f56d89f56.html)

## 6. 验收标准与工程交付

以下数值都是拟定发布门槛。完整实时指导的基准机建议为 iPhone 13（A15），另测较新标准机、Pro 机型、前后摄及至少两个受支持系统版本。在可安装 App 的较老机型上逐项验证，按真机结果开放计数或实时指导，所有机型均可使用手记。使用双教练盲标、真实健身房与家庭录像，按动作、机位和具体纠错分别报告。网络、热负载及置信门槛是报告的一部分。

| 指标 | 测法与目标 |
| --- | --- |
| 持续实时性 | 连续训练 30 分钟，目标预览 ≥30 fps，有效骨架 ≥15 Hz，采集时间戳至骨架显示 P95 ≤120 ms。把“等待足够动作证据”的时间单独报告，证据已经成立至本地提示起播 P95 ≤500 ms。固定亮度、分辨率和电量条件，记录温度状态、耗电、内存和降载后的覆盖率。[Apple 真机模型性能报告](https://developer.apple.com/documentation/coreml/analyzing-a-core-ml-model-s-performance-in-xcode) |
| 次数与保持 | 以完整组为分母，次数平均绝对误差 ≤0.5 次/组，至少 95% 组落在人工计数 ±1 次内。静态保持单独测，目标每 30 秒绝对误差 ≤2 秒。对入镜、半程、停顿、慢速、交替和用户补记分别报告。 |
| 纠错可信度 | 对每个“动作 × 机位 × 提示”，以教练共识为参照，建议精确率 95% 置信区间下限 ≥90%、召回率 ≥75%。按参与者聚类估计区间，列出样本量、教练间一致率和误报/组。在推荐机位且教练判定画面合格的组中，系统给出判断的次数占人工确认次数的比例目标 ≥80%。对确认不可见的样本，错误发出动作纠正的比例 ≤2%。证据稀少的提示维持计数或手记。 |
| 云端教练 | 有网时从组间提问结束到首句通过验证并展示，目标 P95 ≤3 秒。固定评测题覆盖证据不足、重量单位、机位、疼痛、串用户、过期回复和无网。涉及具体表现的事实须能回指证据。测试中编造负重、跨用户数据或未经确认写计划均为阻断项。 |
| 日志可靠性 | 飞行模式完成训练再联网，手机手表同时结束同一组，杀进程恢复，重复上报、跨时区和删除后重同步。验收为已确认的组无丢失、无重复，手工修订可追溯，HealthKit 同次训练只保存一次。 |

同一产品目标下，**教练与数据团队**交付动作词典、授权清单和分歧判例，**算法团队**交付计数基线、时序权重和每条提示的盲测报告，**iOS 团队**交付训练现场、离线日志及真机持续运行结果，**服务团队**交付计划规则、带引用的教练接口和同步删除链路。最终评审用同一堂真实训练串起四方产物，从手机看到的一次动作，一直追到下一组实际采用的建议。
