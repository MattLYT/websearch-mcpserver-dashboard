import { getLocale, t } from './i18n';

const apiBase = 'http://dashboard.local/__admin/api/';

export class ApiError extends Error {
  constructor(public readonly status: number, message: string) {
    super(message);
    this.name = 'ApiError';
  }
}

export async function api<T>(path: string, init?: RequestInit): Promise<T> {
  const base = new URL(apiBase);
  const target = new URL(path.replace(/^\//, ''), base);
  if (target.origin !== base.origin || !target.pathname.startsWith(base.pathname) || target.hash) {
    throw new TypeError('Invalid dashboard API path');
  }
  const headers = new Headers(init?.headers);
  headers.set('Accept', 'application/json');
  headers.set('Accept-Language', getLocale());
  const response = await fetch(target.pathname + target.search, {
    cache: 'no-store', ...init, credentials: 'same-origin', headers,
  });
  const body: unknown = await response.json().catch(() => null);
  if (!response.ok) {
    const problem = body && typeof body === 'object' && 'error' in body ? body.error : undefined;
    throw new ApiError(response.status, typeof problem === 'string' ? problem : `HTTP ${response.status}`);
  }
  if (body === null) throw new ApiError(response.status, t('web.msg.response_is_not_valid_json'));
  return body as T;
}
