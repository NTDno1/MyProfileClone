import crypto from 'crypto';

// Hash password using SHA256
export function hashPassword(password: string): string {
  return crypto.createHash('sha256').update(password).digest('hex');
}

// Read admin credentials dynamically at runtime from environment variables (.env via Docker)
function getAdminUsername(): string {
  return (process.env.ADMIN_USERNAME || 'admin').trim() || 'admin';
}

function getAdminPasswordHash(): string {
  const rawPassword = process.env.ADMIN_PASSWORD !== undefined && process.env.ADMIN_PASSWORD !== ''
    ? process.env.ADMIN_PASSWORD
    : '1122';
  return hashPassword(rawPassword);
}

function getTokenSecret(): string {
  return process.env.ADMIN_TOKEN_SECRET || '';
}

export function verifyAdminCredentials(username: string, password: string): boolean {
  const passwordHash = hashPassword(password);
  return username === getAdminUsername() && passwordHash === getAdminPasswordHash();
}

// Session management (using localStorage on client, cookies on server)
export const AUTH_COOKIE_NAME = 'admin_auth_token';

export function getAuthToken(): string {
  const secret = getTokenSecret();
  const base = secret
    ? hashPassword(`${getAdminUsername()}:${getAdminPasswordHash()}:${secret}`)
    : getAdminPasswordHash();
  return 'admin_authenticated_' + base.substring(0, 16);
}

export function isValidAuthToken(token: string): boolean {
  return token === getAuthToken();
}

