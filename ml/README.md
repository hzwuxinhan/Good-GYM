# iPhone 动作纠错模型的训练与验证

`extract.py` 从真实 RGB 视频提取随仓 RTMPose-t 的 17 点和置信度。`train.py` 学习指定动作、机位和偏差的**一个**分类头，用过去 32 次采样预测当前偏差概率。训练在 CPU 上即可运行。导出的单个 Core ML 模型接受当帧人体裁剪和历史，返回骨架、偏差概率、可观察标志和下一帧所需的历史。

### 已经运行过的真实实验

使用公开的 CFRep 比赛侧面徒手深蹲录像，标签来自作者的逐次裁判判定。正确次数和无效次数可以用于验证训练与部署管线。无效次数可能由深度或伸展等不同原因导致，这些数据无法据此给出“膝盖向内”或某一项具体技术建议。数据源固定在 [CFRep 提交 da6cc27](https://github.com/lc-leonardo/CFRep/tree/da6cc27faad9abb49134bd5ae0e7c96915b76f8e)。

| 划分 | 参与者 | 裁判认定有效 | 裁判认定无效 |
| --- | --- | ---: | ---: |
| 训练 | m1、m2、m3 | 32 | 3 |
| 阈值校准 | m4、w1 | 23 | 1 |
| 独立测试 | w2、w4 | 19 | 6 |

**测试的 25 次中，仅 17 次有至少一帧通过可见关节检查。** 阈值 0.52 下，识别到的无效次数为 0，正确判为有效 4 次，误报 11 次，可见但漏掉的无效次数有 2 次。剩余 8 次无法判断，其中 4 次在裁判标签中为无效。裁判没有提供本次偏差的具体原因或其出现时刻。这是一次失败的质量基线，其权重只作研究复现，输出配置默认禁止发布动作提示。[完整结果](research/cfrep-side-squat-report.json)

本报告使用 `coco_person_score030_nms065_top100_v2` 的人体选框。早先使用 rtmlib 原始封装的实验只按置信度过滤，可能误收非人物框。修正类别处理后，用相同七段原片、参与者划分和参数重新提点、训练、校准及盲测。该样本上的盲测结果相同。早期权重哈希 `499cc4f771133bba74581667a124ec82da8a905b3935ca8eecdea578cee483b2` 只对应历史实验；原实现位于仓库提交 `aaece00`。[历史报告](research/cfrep-side-squat-legacy-all-label-boxes.json)

### 运行环境

从仓库根目录执行。需要 Python 3.12、Git 和可执行的 `ffprobe`（属于 FFmpeg）。训练、评测和导出可以用独立于桌面应用的虚拟环境。以下版本用于 CPU 基线。

```bash
python3.12 -m venv .venv
source .venv/bin/activate
python -m pip install numpy==2.5.5 av==19.0.2 onnxruntime==1.32.0 opencv-python-headless==5.1.0.95
python -m unittest discover -s ml -p 'test*.py'
```

提点使用随仓 YOLOX-nano 的 ONNX 检测结果，按 COCO 人物类别 0 和置信度大于 0.30 取框。`extract.py` 为没有人物或有多个人的帧写入不可评估记录。单人训练录像需保持同一参与者。上传多段历史录像时，人名用同一套匿名 ID，多个机位共享参与者 ID 和原始会话。

### 本机训练具体偏差：正面深蹲膝部向内

从发布页下载 `Segmentation.csv`、`Error_types.csv` 和 `videos.zip`（约 8.4 GB）。可同时下载 `Segmentation.txt` 核对官方字段、视角与错误码。保留解压后的原视频名。作者的 33 点 MediaPipe 归档可另做研究，本命令从 RGB 重新提取与手机一致的 RTMPose 17 点。[REHAB26 原始下载](https://zenodo.org/records/23018128)

在能访问 Zenodo 的 Mac 上，可以用以下命令从同一发布记录断点续传并核对校验值。省略 `--with-videos` 只取小型标注文件。数据保存在本机仓库外。

```sh
python3.12 ml/fetch_rehab26.py --dest "$HOME/Datasets/rehab26" --with-videos
unzip -n "$HOME/Datasets/rehab26/videos.zip" -d "$HOME/Datasets/rehab26"
```

也可在 Mac 上运行 `python ml/fetch_rehab26.py --dest "$HOME/Datasets/rehab26" --with-videos` 下载并校验发布方的 MD5，然后解压视频归档。运行时不传 `--with-videos` 只取两份标注和字段说明。

假设两个 CSV 和解压后的 `videos/` 均在本机目录 `~/Datasets/rehab26` 下，以这个目录作为 `--source` 即可。

```bash
REHAB_DIR="$HOME/Datasets/rehab26"
RUN_DIR=output/rehab26
mkdir -p "$RUN_DIR"
python ml/prepare_rehab26.py --source "$REHAB_DIR" --videos "$REHAB_DIR/videos" --out "$RUN_DIR/labels.csv"
python ml/extract.py --labels "$RUN_DIR/labels.csv" --videos "$REHAB_DIR/videos" --cache "$RUN_DIR/cache"
OPENBLAS_NUM_THREADS=1 python ml/train.py --labels "$RUN_DIR/labels.csv" --cache "$RUN_DIR/cache" --out "$RUN_DIR/model" --exercise bodyweight_squat --view front --criterion knee_moves_inward --joints 5 6 11 12 13 14 15 16
```

导入器按原始错误字典中的膝内移描述匹配唯一编码。自动匹配失败时，先阅读该表的实际描述，再用 `--confirmed-knee-inward-code` 传入核对过的值。主错误或附加错误命中时记为阳性，教练认定整次正确时记为阴性。其他错误的样本留给单独复核。机位按摄像机方位减去人物朝向计算，默认选离正面 10° 以内的拍摄角度，逐次边界按 30 FPS 从闭区间帧号换算成左闭右开秒数。默认按参与者 ID、固定种子划分，5 人时取 3 人训练、1 人校准、1 人盲测。单次小样本盲测只用于研究，调参数时保留外部未见测试集。

这个适配器已按发布方字段说明和测试样例验证。当前环境无法读取 Zenodo 原始文件，实际 REHAB26 全量训练、具体偏差与真机效果尚待验收。

### 复现已完成的 CFRep 对照

```bash
RUN_DIR=output/cfrep
mkdir -p "$RUN_DIR"
git clone --filter=blob:none --no-checkout https://github.com/lc-leonardo/CFRep.git "$RUN_DIR/source"
git -C "$RUN_DIR/source" sparse-checkout init --no-cone
git -C "$RUN_DIR/source" sparse-checkout set --no-cone '/CFRep/squat_side*.mp4' '/CFRep/json_keypoints/squat/squat_side*/*rtmpose-l*.json' '/CFRep/video_config.csv'
git -C "$RUN_DIR/source" checkout --detach da6cc27faad9abb49134bd5ae0e7c96915b76f8e
RGB_DIR="$RUN_DIR/source/CFRep"
python ml/prepare_cfrep.py --root "$RGB_DIR" --out "$RUN_DIR/labels.csv"
python ml/extract.py --labels "$RUN_DIR/labels.csv" --videos "$RGB_DIR" --cache "$RUN_DIR/cache"
OPENBLAS_NUM_THREADS=1 python ml/train.py --labels "$RUN_DIR/labels.csv" --cache "$RUN_DIR/cache" --out "$RUN_DIR/model" --exercise bodyweight_squat --view side --criterion competition_no_rep --joints 5 6 11 12 13 14 15 16 --validation-person m4 w1 --test-person w2 w4
```

适配器交叉核对作者 JSON 的逐次边界和 CSV 中的判定序列，用原片 PTS 换算秒数。相邻重复边界有轻微交叠时剔除重叠帧。文件名中身份不明确的 `m32` 未纳入。“rtmpose-l” JSON 仅提供人工标注和帧号，分类器的骨架均来自重新运行的 **RTMPose-t**。原始数据和个人骨架只保存在执行者本地。上述实测版本的 `head.json` SHA-256 为 `72ef174fa61d48e185f8b9ee84fb302c17a8ee7aa205db92e01a03013983d608`，不同计算平台的浮点数末位可能有差异。

### 用自己的标注

使用仓内[教练 CSV 样表](../docs/form-correction-labels.example.csv)替换适配器的输出，`--videos` 指向原片目录。视频名为该目录下的相对路径。每一行描述同一机位、一次重复和一项技术要点，秒数从视频首帧开始，结束时间不含在区间内。样本 `present`、`absent`、`unobservable` 分别表示出现偏差、可判且未见偏差、无法判定。原片与姿态权重的哈希、提点版本、裁剪位置、原始置信度和时间戳写入各视频对应的 NPZ。改变原始视频或权重后再次提点会更新缓存。数据量大时可按视频切分提点，训练按人和同源画面隔离。

逐次弱阳性只约束该次重复中得分最高的可见窗口。若明确标出 `first_visible_s` 至 `recovered_s`，只在相应可见区间施加阳性监督。无法判断或未评过的要点不参与分类损失。没有现场教练口令也可训练，`actual_cue_s` 不充当错误发生时间。报告衡量按次分类。对同时给出可见起点和恢复点的样本，还统计区间内是否检出、提前触发次数和首次视觉检出的延迟。仅有逐次标签时，这些时间指标留空。实际播报时机、同一次内多个错误与改善效果须另用连续组和事件标注评测。

### 导出和校验

```bash
python -m pip install coremltools==9.0 onnx==1.20.1
POSE=models/rtmpose-t_simcc-body7_pt-body7_420e-256x192-026a1439_20230504.onnx
python ml/export_coreml.py --pose "$POSE" --head "$RUN_DIR/model/head.json" --output "$RUN_DIR/export/FormCoach.mlpackage"
```

导出器在模型旁生成 `FormCoachModel.json`，绑定语义标签、关节、阈值、权重哈希和发布状态。训练头是 32 个历史采样上的单层时序卷积（全窗线性投影）加 ReLU 和二分类输出，共 26,145 个可学习参数。只使用当前和较早的帧，跨中断或失去人物时清空历史。默认采样 15 Hz，实时输入是按 RTMPose 归一化的 RGB 裁剪 `crop [1,3,256,192]` 与 `history [31,51]`，输出为 `keypoints [17,3]`、`next_history [31,51]`、`error_probability [1]`、`observable [1]`。按帧归一化后每关节有相对坐标和可见性。视觉置信度≥0.30、肩及髋能形成参考坐标、关键关节可见时才允许评估。线上语音还需满足发布验证、动作及机位匹配、持续证据和时机策略。

在 Mac 上可给导出命令追加 `--apple-verify-crops crops.npy`，以同一段真实的归一化裁剪序列比较原始 ONNX 和 Core ML 输出。Linux 已验证生成的模型结构及对照数值。持续工作负载、相机端到端延迟和 iPhone 语音提示需在目标设备测量。

iOS 内置的 [RTMPoseTiny.mlpackage](../ios/GoodGym/Models/RTMPoseTiny.mlpackage) 来自同一个随仓 ONNX，SHA-256 为 `a6c2f6a3896a4d51131d14d7a80a3d08b50f559af5a58a45d5b098aef510a70f`。它负责骨架，可单独通过 `python ml/export_coreml.py --pose "$POSE" --pose-only --output "$RUN_DIR/pose-only/RTMPoseTiny.mlpackage"` 重建。实际训练头是否可以播报，另以新用户的盲测、提示时机和真机回放决定。

### QEVD 连续教练反馈与播报时机

从高通发布页获取 FIT-COACH 长序列训练包和用于评估的独立基准包。保留 `feedbacks_long_range.json`、引用的原片和逐帧时间戳 NPY 的目录关系。当前执行环境读取官方下载站时返回 403。导入器依据发布方代码实现，并用符合原始结构的夹具验证了帧时钟、持续文本和转场。尚未在原始 QEVD 数据上拟合播报策略或测量效果。[高通下载](https://www.qualcomm.com/developer/software/qevd-dataset/downloads) · [原始标注读取逻辑](https://github.com/Qualcomm-AI-research/FitCoach/blob/a573ee0b98938b81c1b3e19f94c5fab5d1856f26/src/fitness_datasets/fitcoach.py) · [作者的时钟换算](https://github.com/Qualcomm-AI-research/FitCoach/blob/a573ee0b98938b81c1b3e19f94c5fab5d1856f26/src/utils.py)

```bash
QEVD_DIR="$HOME/Datasets/QEVD-FIT-COACH"
mkdir -p output/qevd
python ml/prepare_qevd.py --root "$QEVD_DIR" --out output/qevd/review.csv
```

每个原始长视频的 `feedbacks` 每帧一条文本，同一句可能连续重复很多帧。`feedback_timestamps` 和 `is_transition` 对应折叠后的非空语句。工具逐段保留有声文本和无标注的间隔，也保留原始帧号、反馈在视频里的秒数及作者标记的转场。视频时钟来自纳秒 NPY；按照作者实现，将其换算成秒并加 28,800 秒后，与反馈时钟对齐，再统一改成距首帧的秒数。时间戳越界、数目不一致时会报错。

评审者可复制导出的 CSV，观看原片并填写下列字段。导入时所有行均为 `unreviewed`，不会把作者的转场、泛泛鼓励或未发声区域冒充动作偏差。可在安静片段新增有不同 `event_id` 的行，标出教练认为应提醒的事件。

| 字段 | 评审口径 |
| --- | --- |
| `person_id, partition, reviewer` | 对参与者去身份化。训练、调参、独立测试分别用 `train`、`validation`、`test`；同一参与者和原视频固定在同一集合。填写负责评审的代号。 |
| `exercise, view, criterion` | 填与模型一致的动作变式、机位和具体要点。多人、其他动作或超出该机位能力的段落保留未审阅。 |
| `kind` | 可选 `correction`（纠正）、`confirmation`（确认改善）、`instruction`（一般指导）、`count`（计数）、`encouragement`（鼓励）、`transition`（转场）、`silence`（已看过并判断该时段应保持安静）。原始无发声且尚未人工检查的时段保留 `unreviewed`。 |
| `review_start_s, review_end_s` | 该要点经人工完整检查的连续范围，左闭右开。明确哪些发声与静默时段有资格进入误报分母。需要时可以拆行或扩大到跨越重复的完整阶段。 |
| `window_start_s, window_end_s, visible_onset_s` | 每次需要纠正或确认的事件填写允许开口窗口，含开始、不含结尾。可选填该机位能首次看出偏差或改善的时刻。`source_feedback_s` 是作者标记的口令时刻，和偏差起点、教练认可的允许窗口分别保存。 |

`train` 部分给出“什么情况下适合提示／确认／保持安静”的监督输入；`validation` 供拟合后的候选策略调阈值、持续证据时长及冷却时间。独立评估使用另行保留的 `test` 参与者和训练场次。发布前，应在目标人群重新录制手机实际给出指导的连续训练，验证语音起播、确认改善及重复打断的真实表现。

实际播报或回放决策分别导出成 CSV，每行一次触发。必要字段为 `model_id,video_file,cue_id,exercise,view,criterion,kind,cue_s,observed_at`。模型 ID 为对应 `head.json` 的 SHA-256。文件名要对应人工核验的视频，`kind` 只收纠正或确认。`cue_s` 与原片共用秒钟，`observed_at` 填 `audio_start`（经观测实际开声）或 `decision`（算法触发）。没有发出任何口令时保留表头，不补造记录。

```bash
python ml/evaluate_cues.py --head "$RUN_DIR/model/head.json" --reviewed output/qevd/reviewed.csv --observed output/qevd/audio-starts.csv --observed-at audio_start --partition test --out output/qevd/timing-report.json
```

评估只在经评审的同模型、机位、动作与要点范围计算。每个实际起播最多匹配同类型的一个窗口，窗口重叠时优先匹配即将结束的窗口。已命中窗口内的额外播报计为重复，其余处于已审范围但未匹配的播报计为窗口外，并按距最近同类窗口的提前、迟到或没有同类事件分类。未审时间上的播报单列。报告逐事件给出命中、漏提醒和额外播报，按纠正和确认分别计算已知最早可见时刻至实际起播的中位数及 P95。审批时使用真实音频起播报告和独立质量报告。具体材料见[语音纠错发布验收](RELEASE.md)。
