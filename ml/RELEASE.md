# 端侧模型的训练导出与语音启用

研究导出只需要姿态权重和训练得到的 head JSON。导出器默认在清单和模型元数据里写入 `validated_for_cues=false`。训练 head 中填入 `true` 会报错。此时可回放模型分数、观察骨架和计数。要让支持的偏差触发中文口令，导出时另传 `--release-approval /path/to/approval.json`。姿态专用模型不接受这项参数。

## 提交哪些证据

教练和评测人员用未参与训练、阈值调节和机位选择的人员及连续组完成盲测。保留实际训练场景的正常重复、自然偏差和遮挡。每个批准只覆盖一组 `exercise`、`view`、`criterion` 和一份精确的模型权重。审阅人核对目标人群、真实机位与设备、教练判例、阈值和指定中文口令，并将报告和签批存放在研究记录里。

| 文件 | 必填内容 |
| --- | --- |
| 签批 JSON | `schema_version=1`，`decision="approve"`，`reviewer`，`representative_population`，`model_id`，`scope`，`cue_types=["correction"]`。`timing_limits` 列出评测前确定的 `min_window_hit_rate` 和 `max_extra_fraction`。两个文件引用 `accuracy_report`、`timing_report` 各含 `path` 和原始文件的 `sha256`。相对路径以签批文件所在目录为起点。 |
| 两份报告的共同字段 | `schema_version=1`，`partition="test"`，`model_id`，`scope`，`people`。模型 ID 为 head JSON 原始字节的 SHA-256。scope 是恰含动作、机位和偏差三个键的对象。匿名人员 ID 需要能跨三次划分追踪到同一人。 |
| 动作表现报告 | `role="form_accuracy_evaluation"`，`development_people` 列出所有训练、验证及调参人员，`people` 为独立盲测人员。`metrics` 包含下表的计数及区间。 |
| 播报窗口报告 | `role="cue_timing_evaluation"`，`observed_at="audio_start"`，`reference_count`，`observed_count`，`cases.correction` 和 `cases.confirmation`。每类含 `references`、`hits`、`missed`、`duplicate`、`outside_window`；总数按已审阅的样本计算。以实际音频起播日志匹配教练允许的提醒窗口，重复或窗外播报记为多余。应随报告保留原始匹配记录、未审阅语音数和延迟分布。 |

动作表现报告采用下列统计。计数分母和同一人的多个重复必须可追溯。项目的当前门槛来自[技术规划](../docs/ios-ai-coach-technology.zh-CN.md)。

| metrics 中的字段 | 定义与检查 |
| --- | --- |
| `event_tp`、`event_fp`、`event_fn` | 按每类偏差一对一匹配事件。召回率 TP / (TP + FN) 至少 0.75。 |
| `participant_clustered_precision_lcb95` | 按人员聚类计算精确率的 95% 置信下限，至少 0.90。审阅人核对统计方法、样本量和原始判例。 |
| `observable_repetitions`、`assessed_observable_repetitions`、`reviewed_normal_repetitions` | 合格画面的可判断次数、实际判定次数、已由教练确认的正常次数。可判断覆盖率至少 0.80。 |
| `unobservable_repetitions`、`false_cue_repetitions_unobservable` | 人工确认画面不足的次数，以及其中系统实际发出错误动作提醒的次数。该比例至多 0.02。 |

当前学习模型的语音类型是纠正。合格的时机报告须包含纠正的命中和参考窗口，命中率及多余播报比例须通过签批里的两个限值。逐条完成对音频起播记录的盲评后，`unreviewed_observations` 应为 0。没有这类音频样本、只记录模型决策时刻、测试身份和开发集重叠、证据字节变化、scope 或模型 ID 不一致，都会阻止语音导出。用户自己设置的计次节奏提醒有独立的规则。

## 设备如何核对

放行时还会核对训练使用的人体检测器权重、图像预处理和类别过滤版本。训练 head 的 `detector_sha256`、`detector_preprocessing`、`detector_selection` 须与 [YOLOX 人体筛选实现](detector.py) 一致。缺少这些记录的旧 head 仍可导出并静默回放。

通过后，导出器把签批文件的 SHA-256 写入模型及配套清单，并在模型中记录最终清单的字节摘要。设备把摘要、模型 ID 和范围与打包的清单核对，匹配后才会使用 App 已收录的口令。清单只保存运行所需字段，评测原始视频、报告和审阅人信息不进入 App。摘要用于绑定精确的文件版本。报告的真实来源、代表性及签批人的权限由负责发布的团队核实。
