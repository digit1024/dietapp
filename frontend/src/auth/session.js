const SESSION_KEY = 'dietapp:session:apiKey';
const DEV_MODE_KEY = 'dietapp:session:devMode';

export function getApiKey() {
  return sessionStorage.getItem(SESSION_KEY);
}

export function setApiKey(apiKey) {
  sessionStorage.removeItem(DEV_MODE_KEY);
  sessionStorage.setItem(SESSION_KEY, apiKey.trim());
}

export function clearApiKey() {
  sessionStorage.removeItem(SESSION_KEY);
}

export function isUnlocked() {
  const key = getApiKey();
  return key !== null && key.length > 0;
}

export function setDevMode() {
  sessionStorage.removeItem(SESSION_KEY);
  sessionStorage.setItem(DEV_MODE_KEY, '1');
}

export function clearDevMode() {
  sessionStorage.removeItem(DEV_MODE_KEY);
}

export function isDevMode() {
  return sessionStorage.getItem(DEV_MODE_KEY) === '1';
}

export function clearSession() {
  clearApiKey();
  clearDevMode();
}
