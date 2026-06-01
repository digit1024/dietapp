const STORAGE_KEY = 'dietapp:credentials:v1';

export function hasCredentials() {
  return localStorage.getItem(STORAGE_KEY) !== null;
}

export function load() {
  const raw = localStorage.getItem(STORAGE_KEY);
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw);
    if (parsed?.v !== 1) return null;
    return parsed;
  } catch {
    return null;
  }
}

export function save(blob) {
  localStorage.setItem(STORAGE_KEY, JSON.stringify(blob));
}

export function clear() {
  localStorage.removeItem(STORAGE_KEY);
}

export function getStoredKeyPrefix() {
  return load()?.keyPrefix ?? null;
}
