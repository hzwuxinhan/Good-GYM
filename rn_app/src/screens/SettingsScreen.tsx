import React from 'react';
import { View, Text, StyleSheet, Button, Alert } from 'react-native';
import { clearWorkoutHistory } from '../storage';

export default function SettingsScreen() {
  const clear = async () => {
    await clearWorkoutHistory();
    Alert.alert('已清除训练记录');
  };

  return (
    <View style={styles.container}>
      <Text style={styles.title}>设置</Text>
      <View style={{ marginTop: 20 }}>
        <Button title="清除训练记录" onPress={clear} color="#d9534f" />
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, padding: 16 },
  title: { fontSize: 22, fontWeight: '600' }
});
