import { useState } from 'react';
import PropTypes from 'prop-types';
import { decryptApiKey } from '../../auth/crypto.js';
import { load, clear, getStoredKeyPrefix } from '../../auth/credentialStore.js';
import { setApiKey } from '../../auth/session.js';
import './AuthScreens.css';

const UnlockScreen = ({ onUnlocked, onReset }) => {
  const [password, setPassword] = useState('');
  const [error, setError] = useState(null);
  const [submitting, setSubmitting] = useState(false);
  const keyPrefix = getStoredKeyPrefix();

  const handleSubmit = async (e) => {
    e.preventDefault();
    setError(null);

    if (!password) {
      setError('Enter your password');
      return;
    }

    const blob = load();
    if (!blob) {
      onReset();
      return;
    }

    setSubmitting(true);
    try {
      const apiKey = await decryptApiKey(blob, password);
      setApiKey(apiKey);
      onUnlocked();
    } catch (err) {
      setError(err.message === 'Wrong password' ? 'Wrong password' : 'Could not unlock');
    } finally {
      setSubmitting(false);
    }
  };

  const handleForgot = () => {
    if (
      window.confirm(
        'Remove stored credentials? You will need your API key again. If you forgot the password, issue a new key on the server.',
      )
    ) {
      clear();
      onReset();
    }
  };

  return (
    <div className="auth-screen">
      <div className="auth-card">
        <h1>Unlock</h1>
        <p className="auth-subtitle">
          Enter your password to decrypt your API key
          {keyPrefix ? ` (${keyPrefix})` : ''}.
        </p>

        <form className="auth-form" onSubmit={handleSubmit}>
          <div className="auth-field">
            <label htmlFor="unlock-password">Password</label>
            <input
              id="unlock-password"
              type="password"
              autoComplete="current-password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
              disabled={submitting}
              autoFocus
            />
          </div>

          {error && <div className="auth-error">{error}</div>}

          <div className="auth-actions">
            <button type="submit" className="auth-btn auth-btn-primary" disabled={submitting}>
              {submitting ? 'Unlocking…' : 'Unlock'}
            </button>
            <button
              type="button"
              className="auth-btn auth-btn-secondary"
              disabled={submitting}
              onClick={handleForgot}
            >
              Forgot password / set up again
            </button>
          </div>
        </form>
      </div>
    </div>
  );
};

UnlockScreen.propTypes = {
  onUnlocked: PropTypes.func.isRequired,
  onReset: PropTypes.func.isRequired,
};

export default UnlockScreen;
