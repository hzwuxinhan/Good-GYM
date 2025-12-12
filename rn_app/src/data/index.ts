import exercises from '../../assets/data/exercises.json';
import goals from '../../assets/data/workout_goals.json';

export const getExercises = async () => {
  // placeholder async API to allow future remote/local overrides
  return exercises as Array<{ id: string; name: string; default_reps: number }>;
};

export const getGoals = async () => {
  return goals as { daily_reps_goal: number; weekly_reps_goal: number };
};
