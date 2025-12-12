import React, { useEffect, useState } from 'react';
import { View, Text, StyleSheet, Button, FlatList, TouchableOpacity } from 'react-native';
import { useNavigation } from '@react-navigation/native';
import { getExercises } from '../data';

export default function HomeScreen() {
  const navigation: any = useNavigation();
  const [exercises, setExercises] = useState<Array<any>>([]);

  useEffect(() => {
    (async () => {
      const list = await getExercises();
      setExercises(list);
    })();
  }, []);

  return (
    <View style={styles.container}>
      <Text style={styles.title}>Good GYM</Text>
      <Text style={styles.subtitle}>智能动作计数 · 训练记录</Text>

      <FlatList
        style={{ marginTop: 20, width: '100%' }}
        data={exercises}
        keyExtractor={(item) => item.id}
        renderItem={({ item }) => (
          <TouchableOpacity
            onPress={() => navigation.navigate('Workout', { exercise: item })}
            style={styles.item}
          >
            <Text style={styles.itemTitle}>{item.name}</Text>
            <Text style={styles.itemSubtitle}>{item.default_reps} 次 / 组</Text>
          </TouchableOpacity>
        )}
      />
    </View>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: 20 },
  title: { fontSize: 32, fontWeight: '700' },
  subtitle: { fontSize: 16, color: '#666', marginTop: 8 }
});
