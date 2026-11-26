# 在 Mac 上运行 GoodGym

使用 Xcode 16 或更新版本，打开 [GoodGym.xcodeproj](GoodGym.xcodeproj)。工程支持 iOS 17 及以上，手表伴侣使用 watchOS 10 及以上。Xcode 需安装对应的平台支持。无需先配置服务端就能运行本机训练和日志。

在仓库根目录执行下面的命令，用安装好的 iPhone 模拟器构建 App 并运行测试。只检查编译时可传入 `build`。选择特定模拟器可以设置 `GOODGYM_SIMULATOR_ID`。

```sh
ios/check-mac.sh
```

真机运行时选择 GoodGym scheme，连接 iPhone 并选为运行目标。在工程的 Signing & Capabilities 中选择自己的开发 Team。模拟器构建无需签名。若默认 Bundle ID 已被使用，可在工程级构建设置中更改 `GOODGYM_BUNDLE_ID`，手机、手表及测试包从它派生。若使用苹果健康写入，签名配置需支持 HealthKit。摄像头、机位转换、语音以及持续运行表现需用真机检验。

可以先在“今天”新建一堂训练，手记一组或进入相机，完成后在“记录”查看。云教练在用户配置 HTTPS 研究服务并选择发送的数据后接入，供应商密钥保存在服务端。收到训练建议后，只有用户确认才会填入下一组草稿。

工程以 Xcode 同步文件夹维护 Swift 和模型资源；动作目录来自[仓库动作配置](../data/exercises.json)。未经验证的纠错研究权重不能用于给用户实时播报。各功能的验收记录与资源缺口见[开发待办](../docs/DEVELOPMENT-TODO.zh-CN.md)。
