import AsyncStorage from '@react-native-async-storage/async-storage';

const HISTORY_KEY = 'GOOD_GYM_HISTORY_V1';

export async function saveWorkoutSession(session: { reps: number; timestamp: number }) {
  try {
    const raw = await AsyncStorage.getItem(HISTORY_KEY);
    const arr = raw ? JSON.parse(raw) : [];
    arr.unshift(session);
    await AsyncStorage.setItem(HISTORY_KEY, JSON.stringify(arr.slice(0, 1000)));
  } catch (e) {
    console.warn('save error', e);
  }
}

export async function loadWorkoutHistory() {
  try {
    const raw = await AsyncStorage.getItem(HISTORY_KEY);
    return raw ? JSON.parse(raw) : [];
  } catch (e) {
    console.warn('load error', e);
    return [];
  }
}

export async function clearWorkoutHistory() {
  try {
    await AsyncStorage.removeItem(HISTORY_KEY);
  } catch (e) {
    console.warn('clear error', e);
  }
}
