import { useContext } from 'react';
import { AuthContext } from './authContext.js';

export function useAuth() {
  const ctx = useContext(AuthContext);
  if (!ctx) {
    throw new Error('useAuth must be used within AuthProvider after authentication');
  }
  return ctx;
}

export function useAuthOptional() {
  return useContext(AuthContext);
}
