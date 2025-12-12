import React, { useEffect, useState } from 'react';
import { View, Text, StyleSheet, Button } from 'react-native';
import PoseProcessor from '../services/poseProcessor';
import { saveWorkoutSession } from '../storage';
import { useRoute } from '@react-navigation/native';

type RouteParams = { exercise?: { id: string; name: string; default_reps?: number } };

export default function WorkoutScreen() {
  const route = useRoute();
  const params = (route as any).params as RouteParams;
  const exercise = params?.exercise;

  const [running, setRunning] = useState(false);
  const [reps, setReps] = useState(0);

  useEffect(() => {
    const handler = (_payload: any) => setReps((r) => r + (_payload?.reps || 1));
    const sub = PoseProcessor.on('rep', handler);
    return () => {
      try {
        if (sub && typeof sub.remove === 'function') sub.remove();
        else PoseProcessor.removeListener && PoseProcessor.removeListener('rep', handler);
      } catch (e) {}
    };
  }, []);

  const toggle = async () => {
    if (running) {
      await saveWorkoutSession({ reps, timestamp: Date.now() });
      PoseProcessor.stop();
      setRunning(false);
    } else {
      setReps(0);
      PoseProcessor.start();
      setRunning(true);
    }
  };

  return (
    <View style={styles.container}>
      <Text style={styles.title}>{exercise ? exercise.name : '训练中'}</Text>

      <View style={styles.counterWrap}>
        <View style={styles.counterCircle}>
          <Text style={styles.counter}>{reps}</Text>
        </View>
      </View>

      <View style={{ width: '60%' }}>
        <Button title={running ? '结束训练' : '开始训练'} onPress={toggle} />
      </View>

      <Text style={styles.note}>实时姿态检测为占位实现，iOS 上请参考 README 中的原生集成指引。</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: 20 },
  title: { fontSize: 22, fontWeight: '700' },
  counterWrap: { marginVertical: 20 },
  counterCircle: { width: 160, height: 160, borderRadius: 80, backgroundColor: '#f2f2f7', alignItems: 'center', justifyContent: 'center', shadowColor: '#000', shadowOpacity: 0.05, shadowRadius: 8 },
  counter: { fontSize: 56, fontWeight: '800' },
  note: { marginTop: 20, color: '#666', textAlign: 'center', paddingHorizontal: 12 }
});
