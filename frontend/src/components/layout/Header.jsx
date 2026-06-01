import { useAuth } from '../../auth/useAuth.js';
import './Header.css';

const Header = () => {
  const { keyPrefix, isDevMode, lock, removeKey } = useAuth();

  return (
    <header className="header">
      <div className="header-row">
        <div>
          <h1>Diet Tracker</h1>
          <p className="subtitle">Track your meals, calories, and macros</p>
        </div>
        <div className="header-auth">
          {isDevMode && (
            <span className="header-key-badge header-key-badge--dev">Dev mode (no API key)</span>
          )}
          {keyPrefix && !isDevMode && (
            <span className="header-key-badge" title="Stored API key prefix">
              {keyPrefix}
            </span>
          )}
          {!isDevMode && (
            <button type="button" className="header-auth-btn" onClick={lock}>
              Lock
            </button>
          )}
          <button
            type="button"
            className="header-auth-btn header-auth-btn--danger"
            onClick={() => {
              if (window.confirm('Remove API key from this browser?')) {
                removeKey();
              }
            }}
          >
            Remove key
          </button>
        </div>
      </div>
    </header>
  );
};

export default Header;
