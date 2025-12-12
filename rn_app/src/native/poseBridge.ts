import { NativeModules, NativeEventEmitter, Platform } from 'react-native';

const native = (NativeModules as any).GoodGymPoseEmitter || null;

class PoseBridge {
  private emitter: any | null = null;

  constructor() {
    if (native && Platform.OS === 'ios') {
      try {
        this.emitter = new NativeEventEmitter(native);
      } catch (e) {
        this.emitter = null;
      }
    }
  }

  start() {
    if (native && typeof native.start === 'function') native.start();
  }

  stop() {
    if (native && typeof native.stop === 'function') native.stop();
  }

  addListener(handler: (payload: any) => void) {
    if (!this.emitter) return { remove: () => {} };
    const sub = this.emitter.addListener('onRep', handler);
    return sub;
  }
}

export default new PoseBridge();

/* Usage in JS:
import PoseBridge from '../native/poseBridge';
const sub = PoseBridge.addListener(p => console.log('rep', p));
PoseBridge.start();
// later
sub.remove();
PoseBridge.stop();
*/
