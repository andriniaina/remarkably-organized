import { redirect } from '@sveltejs/kit';
import type { Cookies } from '@sveltejs/kit';
import { exchangeCode } from '$lib/server/google-auth';

/** Completes the Google consent flow, stores the refresh token, and returns to the planner. */
export async function GET({ url, cookies }: { url: URL; cookies: Cookies }) {
	const code = url.searchParams.get('code');
	const state = url.searchParams.get('state');
	const expectedState = cookies.get('google_oauth_state');
	const error = url.searchParams.get('error');

	cookies.delete('google_oauth_state', { path: '/' });

	if (error)
		return redirect(
			303,
			`/planner?calendarAuth=error&reason=${encodeURIComponent(error)}`,
		);
	if (!code) return redirect(303, `/planner?calendarAuth=missing-code`);
	if (!state || state !== expectedState)
		return redirect(303, `/planner?calendarAuth=state-mismatch`);

	try {
		await exchangeCode(url.origin, code);
	} catch (e) {
		const reason = e instanceof Error ? e.message : 'unknown';
		return redirect(
			303,
			`/planner?calendarAuth=error&reason=${encodeURIComponent(reason)}`,
		);
	}

	return redirect(303, `/planner?calendarAuth=ok`);
}
