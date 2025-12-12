import React, { useEffect, useState } from 'react';
import { View, Text, StyleSheet, FlatList } from 'react-native';
import { loadWorkoutHistory } from '../storage';
import { getGoals } from '../data';

export default function StatsScreen() {
  const [history, setHistory] = useState<any[]>([]);
  const [goals, setGoals] = useState<{ daily_reps_goal: number; weekly_reps_goal: number } | null>(null);

  useEffect(() => {
    (async () => {
      const h = await loadWorkoutHistory();
      setHistory(h);
      const g = await getGoals();
      setGoals(g);
    })();
  }, []);

  return (
    <View style={styles.container}>
      <Text style={styles.title}>训练记录</Text>
      {goals ? (
        <View style={styles.goalCard}>
          <Text>今日目标：{goals.daily_reps_goal} 次</Text>
          <Text>本周目标：{goals.weekly_reps_goal} 次</Text>
        </View>
      ) : null}
      <FlatList
        data={history}
        keyExtractor={(item) => String(item.timestamp)}
        renderItem={({ item }) => (
          <View style={styles.row}>
            <Text>{new Date(item.timestamp).toLocaleString()}</Text>
            <Text style={styles.bold}>{item.reps} 次</Text>
          </View>
        )}
      />
    </View>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, padding: 16 },
  title: { fontSize: 22, fontWeight: '600', marginBottom: 12 },
  row: { flexDirection: 'row', justifyContent: 'space-between', paddingVertical: 12, borderBottomWidth: 1, borderBottomColor: '#eee' },
  bold: { fontWeight: '700' }
});
