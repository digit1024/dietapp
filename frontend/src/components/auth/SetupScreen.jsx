import { useState, useEffect } from 'react';
import PropTypes from 'prop-types';
import { encryptApiKey, API_KEY_PATTERN } from '../../auth/crypto.js';
import { save } from '../../auth/credentialStore.js';
import { setApiKey } from '../../auth/session.js';
import { probeAuthRequired } from '../../services/api.js';
import './AuthScreens.css';

const SetupScreen = ({ onComplete, onDevMode }) => {
  const [apiKey, setApiKeyValue] = useState('');
  const [password, setPassword] = useState('');
  const [confirmPassword, setConfirmPassword] = useState('');
  const [error, setError] = useState(null);
  const [submitting, setSubmitting] = useState(false);
  const [authRequired, setAuthRequired] = useState(true);
  const [probing, setProbing] = useState(true);

  useEffect(() => {
    let cancelled = false;
    (async () => {
      try {
        const required = await probeAuthRequired();
        if (!cancelled) setAuthRequired(required);
      } finally {
        if (!cancelled) setProbing(false);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, []);

  const handleSubmit = async (e) => {
    e.preventDefault();
    setError(null);

    const trimmedKey = apiKey.trim();
    if (!trimmedKey) {
      setError('Enter an API key');
      return;
    }
    if (!API_KEY_PATTERN.test(trimmedKey)) {
      setError('API key should look like dk_… (from npm run auth:issue-key)');
      return;
    }
    if (password.length < 8) {
      setError('Password must be at least 8 characters');
      return;
    }
    if (password !== confirmPassword) {
      setError('Passwords do not match');
      return;
    }

    setSubmitting(true);
    try {
      const blob = await encryptApiKey(trimmedKey, password);
      save(blob);
      setApiKey(trimmedKey);
      onComplete();
    } catch (err) {
      setError(err.message || 'Setup failed');
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div className="auth-screen">
      <div className="auth-card">
        <h1>Connect to your server</h1>
        <p className="auth-subtitle">
          Your API key is encrypted in this browser. Choose a password to protect it.
          The password is never stored.
        </p>

        <form className="auth-form" onSubmit={handleSubmit}>
          <div className="auth-field">
            <label htmlFor="api-key">API key</label>
            <input
              id="api-key"
              type="password"
              autoComplete="off"
              value={apiKey}
              onChange={(e) => setApiKeyValue(e.target.value)}
              placeholder="dk_…"
              disabled={submitting}
            />
            <p className="auth-hint">
              Issue on the server: <code>npm run auth:issue-key</code>
            </p>
          </div>

          <div className="auth-field">
            <label htmlFor="password">Encryption password</label>
            <input
              id="password"
              type="password"
              autoComplete="new-password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
              disabled={submitting}
            />
          </div>

          <div className="auth-field">
            <label htmlFor="confirm-password">Confirm password</label>
            <input
              id="confirm-password"
              type="password"
              autoComplete="new-password"
              value={confirmPassword}
              onChange={(e) => setConfirmPassword(e.target.value)}
              disabled={submitting}
            />
          </div>

          {error && <div className="auth-error">{error}</div>}

          <div className="auth-actions">
            <button type="submit" className="auth-btn auth-btn-primary" disabled={submitting}>
              {submitting ? 'Saving…' : 'Save and continue'}
            </button>

            {!probing && !authRequired && (
              <button
                type="button"
                className="auth-btn auth-btn-secondary"
                disabled={submitting}
                onClick={onDevMode}
              >
                Continue without API key (dev only)
              </button>
            )}
          </div>
        </form>
      </div>
    </div>
  );
};

SetupScreen.propTypes = {
  onComplete: PropTypes.func.isRequired,
  onDevMode: PropTypes.func.isRequired,
};

export default SetupScreen;
