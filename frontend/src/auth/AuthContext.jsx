import { useState, useCallback } from 'react';
import { AuthContext } from './authContext.js';
import PropTypes from 'prop-types';
import {
  hasCredentials,
  clear as clearCredentials,
  getStoredKeyPrefix,
} from './credentialStore.js';
import {
  isUnlocked,
  isDevMode,
  clearApiKey,
  clearSession,
  setDevMode,
} from './session.js';
import SetupScreen from '../components/auth/SetupScreen.jsx';
import UnlockScreen from '../components/auth/UnlockScreen.jsx';
import '../components/auth/AuthScreens.css';

function getInitialStatus() {
  if (isUnlocked()) return 'unlocked';
  if (isDevMode()) return 'dev';
  if (hasCredentials()) return 'unlock';
  return 'setup';
}

export function AuthProvider({ children }) {
  const [status, setStatus] = useState(getInitialStatus);
  const [authError, setAuthError] = useState(null);

  const handleSetupComplete = () => {
    setAuthError(null);
    setStatus('unlocked');
  };

  const handleDevMode = () => {
    setAuthError(null);
    setDevMode();
    setStatus('dev');
  };

  const handleUnlocked = () => {
    setAuthError(null);
    setStatus('unlocked');
  };

  const handleReset = () => {
    setAuthError(null);
    setStatus('setup');
  };

  const lock = useCallback(() => {
    clearApiKey();
    setAuthError(null);
    setStatus(hasCredentials() ? 'unlock' : 'setup');
  }, []);

  const removeKey = useCallback(() => {
    clearCredentials();
    clearSession();
    setAuthError(null);
    setStatus('setup');
  }, []);

  const handleAuthFailure = useCallback((message) => {
    setAuthError(message || 'API key invalid or revoked');
    lock();
  }, [lock]);

  const value = {
    status,
    isAuthenticated: status === 'unlocked' || status === 'dev',
    keyPrefix: status === 'unlocked' ? getStoredKeyPrefix() : null,
    isDevMode: status === 'dev',
    authError,
    clearAuthError: () => setAuthError(null),
    lock,
    removeKey,
    handleAuthFailure,
  };

  if (status === 'setup') {
    return (
      <SetupScreen onComplete={handleSetupComplete} onDevMode={handleDevMode} />
    );
  }

  if (status === 'unlock') {
    return (
      <UnlockScreen onUnlocked={handleUnlocked} onReset={handleReset} />
    );
  }

  return (
    <AuthContext.Provider value={value}>
      {authError && (
        <div className="auth-banner auth-error" role="alert">
          {authError}
          <button type="button" className="auth-banner-dismiss" onClick={() => setAuthError(null)}>
            Dismiss
          </button>
        </div>
      )}
      {children}
    </AuthContext.Provider>
  );
}

AuthProvider.propTypes = {
  children: PropTypes.node,
};
