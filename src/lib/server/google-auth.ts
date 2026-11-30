import { env } from '$env/dynamic/private';
import { readFile, writeFile, unlink, mkdir } from 'node:fs/promises';
import { dirname } from 'node:path';

/** The scope needed to read calendar events. */
export const CALENDAR_SCOPES = ['https://www.googleapis.com/auth/calendar.readonly'];

const AUTH_URL = 'https://accounts.google.com/o/oauth2/v2/auth';
const TOKEN_URL = 'https://oauth2.googleapis.com/token';

/** Where the consent flow's refresh token is kept between runs. */
const TOKEN_FILE = env.GOOGLE_API_TOKEN_FILE || '.google-calendar-token.json';

export interface GoogleTokens {
	refresh_token?: string;
	access_token?: string;
	expires_at?: number;
}

export function getClientCredentials(): { clientId: string; clientSecret: string } {
	const clientId = env.GOOGLE_API_CLIENT_ID;
	const clientSecret = env.GOOGLE_API_CLIENT_SECRET;
	if (!clientId || !clientSecret) {
		throw new Error('Missing GOOGLE_API_CLIENT_ID / GOOGLE_API_CLIENT_SECRET in .env');
	}
	return { clientId, clientSecret };
}

/** The OAuth redirect URI. `origin` is the request origin (e.g. http://localhost:5173). */
export function getRedirectURI(origin: string): string {
	return env.GOOGLE_API_REDIRECT_URI || `${origin}/api/auth/callback`;
}

/** Builds the consent URL the browser is redirected to. */
export function buildConsentURL(origin: string, state: string): string {
	const { clientId } = getClientCredentials();
	const searchParams = new URLSearchParams({
		client_id: clientId,
		redirect_uri: getRedirectURI(origin),
		response_type: 'code',
		scope: CALENDAR_SCOPES.join(' '),
		access_type: 'offline',
		// Force the consent screen so a refresh token is always issued.
		prompt: 'consent',
		include_granted_scopes: 'true',
		state,
	});
	return `${AUTH_URL}?${searchParams.toString()}`;
}

interface TokenResponse {
	access_token?: string;
	refresh_token?: string;
	expires_in?: number;
	error?: string;
	error_description?: string;
}

/** Exchanges an authorization code for tokens and persists the refresh token. */
export async function exchangeCode(origin: string, code: string): Promise<GoogleTokens> {
	const { clientId, clientSecret } = getClientCredentials();
	const response = await fetch(TOKEN_URL, {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
		body: new URLSearchParams({
			code,
			client_id: clientId,
			client_secret: clientSecret,
			redirect_uri: getRedirectURI(origin),
			grant_type: 'authorization_code',
		}),
	});
	const data = (await response.json()) as TokenResponse;
	if (!response.ok || !data.access_token) {
		throw new Error(
			`Token exchange failed: ${data.error || response.status} ${data.error_description || ''}`.trim(),
		);
	}
	const tokens = toTokens(data);
	if (!tokens.refresh_token) {
		throw new Error(
			'No refresh token returned. Revoke the app in your Google account and retry.',
		);
	}
	await saveTokens(tokens);
	return tokens;
}

function toTokens(data: TokenResponse, previous?: GoogleTokens): GoogleTokens {
	return {
		refresh_token: data.refresh_token || previous?.refresh_token,
		access_token: data.access_token,
		expires_at: data.expires_in ? Date.now() + data.expires_in * 1000 : undefined,
	};
}

export async function readTokens(): Promise<GoogleTokens | undefined> {
	// A refresh token placed directly in .env wins over the token file.
	if (env.GOOGLE_API_REFRESH_TOKEN)
		return { refresh_token: env.GOOGLE_API_REFRESH_TOKEN };
	try {
		return JSON.parse(await readFile(TOKEN_FILE, 'utf8')) as GoogleTokens;
	} catch {
		return undefined;
	}
}

async function saveTokens(tokens: GoogleTokens): Promise<void> {
	await mkdir(dirname(TOKEN_FILE), { recursive: true });
	await writeFile(TOKEN_FILE, JSON.stringify(tokens, null, 2), { mode: 0o600 });
}

export async function clearTokens(): Promise<void> {
	await unlink(TOKEN_FILE).catch(() => {});
}

/**
 * Returns a valid access token, refreshing it with the stored refresh token
 * when the cached access token is missing or about to expire.
 */
export async function getAccessToken(): Promise<string> {
	const tokens = await readTokens();
	if (!tokens?.refresh_token) {
		throw new Error('No calendar consent yet. Visit /api/auth/google to authorize.');
	}
	if (
		tokens.access_token &&
		tokens.expires_at &&
		tokens.expires_at > Date.now() + 60_000
	) {
		return tokens.access_token;
	}
	const { clientId, clientSecret } = getClientCredentials();
	const response = await fetch(TOKEN_URL, {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
		body: new URLSearchParams({
			client_id: clientId,
			client_secret: clientSecret,
			refresh_token: tokens.refresh_token,
			grant_type: 'refresh_token',
		}),
	});
	const data = (await response.json()) as TokenResponse;
	if (!response.ok || !data.access_token) {
		throw new Error(
			`Token refresh failed: ${data.error || response.status} ${data.error_description || ''}`.trim(),
		);
	}
	const updated = toTokens(data, tokens);
	await saveTokens(updated);
	return updated.access_token as string;
}
