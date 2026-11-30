import { buildConsentURL } from '$lib/server/google-auth';

/** Kicks off the Google consent flow for reading calendar events. */
export function GET({ url }: { url: URL }) {
	const state = crypto.randomUUID();
	const target = buildConsentURL(url.origin, state);
	return new Response(null, {
		status: 302,
		headers: {
			Location: target,
			'Set-Cookie': `google_oauth_state=${state}; Path=/; HttpOnly; SameSite=Lax; Max-Age=600`,
		},
	});
}
