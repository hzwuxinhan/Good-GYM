
iOS Native Pose Module (Swift + React Native bridge)

This folder contains a minimal example showing how to implement a native iOS module
that runs pose inference (CoreML/Vision recommended) and emits events to JavaScript.

Important: If you use Expo managed workflow you must either eject (prebuild) or
use an Expo config plugin to include native code. The steps below assume a bare
or prebuilt iOS project.

Prerequisites
- macOS with Xcode 14+ and command-line tools
- Python + coremltools installed for ONNX -> CoreML conversion (see `rn_app/tools`)
- The ONNX models in the repository (`/models/*.onnx`) to convert to `.mlmodel`

Files included
- `GoodGymPoseEmitter.h` / `GoodGymPoseEmitter.m` — Objective-C `RCTEventEmitter` bridging to JS. Exposes `start()` / `stop()` and emits `onRep` events.
- `GoodGymPose.swift` — Swift singleton stub that listens for start/stop notifications and posts `GoodGymPoseRepNotification` when it detects a rep (placeholder simulator).

Step A — Convert ONNX -> CoreML (on macOS)
1. Create and activate a Python virtualenv, install dependencies:

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install coremltools onnx
```

2. Run the provided wrapper to convert all ONNX models in `models/`:

```bash
cd rn_app
./tools/convert_models.sh
```

3. The script writes `.mlmodel` files to `rn_app/ios/Models` — inspect them and verify model inputs/outputs using `coremltools` utilities if needed.

Step B — Add .mlmodel to Xcode
1. Open your Xcode workspace (if using CocoaPods, open `ios/YourApp.xcworkspace`).
2. Drag the generated `.mlmodel` files into the Xcode project navigator, ideally under an `Models` group. When prompted, ensure "Add to targets" is checked for your app target.
3. Xcode will compile `.mlmodel` into `.mlmodelc` at build time.

Step C — Add native source files to the Xcode project
1. Add `GoodGymPose.swift`, `GoodGymPoseEmitter.h` and `GoodGymPoseEmitter.m` to the app target.
2. If you do not yet have Swift in the project, Xcode will ask to create a bridging header — allow it.
3. In `Info.plist` add `NSCameraUsageDescription` with a user-facing reason string.

Step D — Implement inference (replace the simulator)
- Replace the simulator `simulateLoop()` in `GoodGymPose.swift` with real inference:
  - Use `VNCoreMLModel` and `VNCoreMLRequest` (Vision framework) to perform inference on camera frames.
  - Prefer `AVCaptureSession` with `AVCaptureVideoDataOutput` and process CMSampleBuffer on a background queue.
  - When your model detects a rep, post `NotificationCenter.default.post(name: Notification.Name("GoodGymPoseRepNotification"), object: nil, userInfo: ["reps": 1, "timestamp": Date().timeIntervalSince1970])`.

Step E — Build & run
1. If you use Expo managed workflow: run `npx expo prebuild` to generate native iOS project, or eject to bare React Native.
2. In the project root, run:

```bash
# install pods if needed
cd ios
pod install
open YourApp.xcworkspace
# then in Xcode select a device/simulator and run
```

Or from the RN project root:

```bash
npx react-native run-ios
```

Step F — JS integration and testing
1. From JS, call the native module and listen to events. Example using the included helper `src/native/poseBridge.ts`:

```ts
import PoseBridge from './src/native/poseBridge';

const sub = PoseBridge.addListener(p => console.log('onRep', p));
PoseBridge.start();
// after a while
sub.remove();
PoseBridge.stop();
```

2. Alternatively use `NativeModules` + `NativeEventEmitter` directly:

```ts
import { NativeModules, NativeEventEmitter } from 'react-native';
const { GoodGymPoseEmitter } = NativeModules;
const emitter = new NativeEventEmitter(GoodGymPoseEmitter);
const sub = emitter.addListener('onRep', p => console.log(p));
GoodGymPoseEmitter.start();
```

3. Use Xcode's console and `npx react-native log-ios` to follow logs. If events are not received, ensure:
  - The native module is compiled into the app target.
  - Objective-C/Swift bridging header is present and correct.
  - Notifications are posted with the expected name `GoodGymPoseRepNotification`.

Troubleshooting
- If `NativeModules.GoodGymPoseEmitter` is undefined in JS, ensure you rebuilt the native app after adding the module and that you are running a native build (Expo managed won't expose native modules without prebuild/eject).
- For camera permission errors add `NSCameraUsageDescription` to `Info.plist` and re-run.
- Use breakpoints in Swift and debug logs to ensure inference loop runs and posts notifications.

Security & Performance
- Run model inference off the main thread.
- Limit inference rate (e.g., 15-30 FPS) depending on model and device.
- Consider quantizing/optimizing models for mobile (coremltools quantization, or TFLite with delegates).

If you want, I can produce a small example Xcode target structure or a more complete Swift implementation using Vision + CoreML to get you started.
