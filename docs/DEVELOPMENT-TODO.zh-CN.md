# iOS AI 健身教练开发待办

终态是固定一部 iPhone 即可边练边看骨架，在可观察的偏差出现时收到本地纠正，组间能和云教练交流，长期使用同一本计划和训练日志。实现以[产品规划](ios-ai-coach-product.zh-CN.md)和[技术规划](ios-ai-coach-technology.zh-CN.md)为准。研究动作样例用于打通和检验链路，动作库按要点和机位记录可用能力。

| 交付 | 状态 | 当前工作及验收证据 |
| --- | --- | --- |
| iOS 工程与四个主入口 | 已接线，待 Xcode | 今天、计划、记录、教练与相机入口，iOS、watchOS 与测试 targets 都已落盘。工程引用和 Swift 语法在 Linux 核查。[Mac 验证入口](../ios/check-mac.sh) |
| 训练日志、计划、历史 | 本地域逻辑已测，待界面验收 | SQLite 保存组次、重量、RIR 和休息。支持模板、日历、编辑、容量、导出与删除。实库回放覆盖重复保存、重启、手改保留原观测及过期提案。[训练日志](../ios/GoodGym/Journal/) · [回归测试](../ios/GoodGymTests/) |
| 相机、骨架、计次 | 实现已接线，待真机 | 包内含真实 RTMPose-t Core ML 权重。已有前后摄、横竖屏、画面不足和计次。计次逻辑已测试完整回程、停顿和遮挡。可选择个人节奏目标，按相邻自动计次数值提示。[相机](../ios/GoodGym/Camera/) · [姿态模型](../ios/GoodGym/Models/) |
| 本地模型与动态纠错 | 训练链路已跑通，动作质量未达标 | 已实现逐帧提点、按人划分训练、组合导出和端侧读取。CFRep 侧面深蹲竞赛判罚盲测中 6 次判罚命中 0 次，该标签也不能监督膝向内移动。研究模型关闭用户提示。待取得细粒度样本，进行独立教练评测与真机对齐。[盲测结果](../ml/research/cfrep-side-squat-report.json) · [数据与复现](../ml/README.md) |
| 云教练与训练证据 | 本地接口已测，待真实供应商 | 可选 HTTPS 服务、服务端模型凭据、组证据校验、下一组草稿与离线回退已连接。需单独验证真实回答和响应延迟。[服务](../service/) · [客户端](../ios/GoodGym/Coach/) |
| 跨设备及系统集成 | 已接线，待设备联调 | 手表记组、休息、离线队列与重发。账户同步单独授权，有 SQLite outbox、墓碑与冲突选择。苹果健康由用户显式写入已完成训练。待真实账号双端和配对手表、健康授权测试。[手表](../ios/WatchApp/) · [同步](../service/sync.py) |
| 真机与训练效果验收 | 待 Mac 接入 | 用户已确认可提供 Mac 与 iPhone，稍后将在 Mac 的 Codex 打开项目。需实际 Xcode 构建、摄像头镜像/遮挡/多人测试、持续 30 分钟运行及新参与者教练盲评。 |

每次开发推进后更新状态、可复验的证据与还缺的资源。源码存在、自动检查通过、真机通过和真实训练效果分别记录。

### 最新交接与可复验检查

- **Mac 工程。** 开发使用 [ios/ai-coach 分支](https://github.com/hzwuxinhan/Good-GYM/tree/ios/ai-coach)。运行 `ios/check-mac.sh` 验证 iOS 工程、配套手表 target 和测试。测试还会从 App 载入实际编译后的 RTMPose 模型，与仓内 ONNX 对同一数值输入的 17 个点作比较。真实摄像头、无线手表和苹果健康授权仍需设备。
- **接口。** 仓库根目录运行 `python -m unittest service.test_coach service.test_sync`。已在独立账户间验证不可见性、重试、删除、中文回答中的证据、增加或减少负荷的条件。云教练还需普通百炼或其他可用于 App 后端的模型凭据和受信 HTTPS 服务。用户提供的 Token Plan 地址限定在工具内交互使用，本次没有携带其密钥向上游发起请求。[提供商说明](https://help.aliyun.com/zh/model-studio/token-plan-permissions-and-usage)
- **训练。** 运行 `python -m unittest discover -s ml -p 'test*.py'` 检查数据划分、时序及提示评估。正面膝部轨迹实验需原始 RGB、`Segmentation.csv` 和 `Error_types.csv`。云端执行环境无法访问 Zenodo。连续录像的“何时可看出、何时适合提醒、何时恢复”由教练独立复核。[原始数据](https://zenodo.org/records/23018128)
