import { NativeModules, NativeEventEmitter, Platform } from 'react-native';

type Handler = (...args: any[]) => void;

class JSProcessor {
  private running = false;
  private timer: any = null;
  private handlers: Set<Handler> = new Set();

  on(event: string, handler: Handler) {
    if (event !== 'rep') return () => {};
    this.handlers.add(handler);
    return { remove: () => this.removeListener(event, handler) };
  }

  removeListener(event: string, handler: Handler) {
    if (event !== 'rep') return;
    this.handlers.delete(handler);
  }

  start() {
    if (this.running) return;
    this.running = true;
    this.loop();
  }

  stop() {
    this.running = false;
    if (this.timer) {
      clearTimeout(this.timer);
      this.timer = null;
    }
  }

  private loop() {
    if (!this.running) return;
    const delay = 1500 + Math.random() * 2000;
    this.timer = setTimeout(() => {
      this.handlers.forEach(h => h({ reps: 1, timestamp: Date.now() }));
      this.loop();
    }, delay);
  }
}

class NativeProcessor {
  private nativeModule: any;
  private emitter: any | null = null;
  private subscriptions: Set<any> = new Set();

  constructor(nativeModule: any) {
    this.nativeModule = nativeModule;
    try {
      this.emitter = new NativeEventEmitter(nativeModule);
    } catch (e) {
      this.emitter = null;
    }
  }

  on(event: string, handler: Handler) {
    if (!this.emitter) return { remove: () => {} };
    const sub = this.emitter.addListener('onRep', handler);
    this.subscriptions.add(sub);
    return sub;
  }

  removeListener(event: string, handler: Handler) {
    // NativeEventEmitter subscription objects provide remove()
    for (const s of Array.from(this.subscriptions)) {
      try { s.remove(); } catch (e) {}
      this.subscriptions.delete(s);
    }
  }

  start() {
    try { this.nativeModule.start(); } catch (e) {}
  }

  stop() {
    try { this.nativeModule.stop(); } catch (e) {}
  }
}

const native = (NativeModules && (NativeModules as any).GoodGymPoseEmitter) || null;

const processor = native && Platform.OS === 'ios' ? new NativeProcessor(native) : new JSProcessor();

export default processor as any;

/*
  Notes:
  - This module prefers the iOS native module `GoodGymPoseEmitter` when available.
  - If running under Expo managed workflow without ejecting, native module will not be available and JS fallback simulator runs.
  - To enable native integration in Expo, run `npx expo prebuild` / `expo run:ios` or eject to bare RN.

  ONNX -> CoreML conversion and adding a CoreML model to the Xcode target is covered in `../ios/README.md`.
*/
