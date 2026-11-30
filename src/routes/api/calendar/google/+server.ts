import { json } from '@sveltejs/kit';
import { fetchGoogleCalendarEvents } from '$lib/server/google-calendar';

/** Returns the user's Google calendar events for the [start, end) millisecond window. */
export async function GET({ url }: { url: URL }) {
	const now = Date.now();
	const after = +(url.searchParams.get('start') || now);
	const before = +(url.searchParams.get('end') || now + 365 * 86400000);
	try {
		return json({ events: await fetchGoogleCalendarEvents(after, before) });
	} catch (error) {
		return json(
			{ events: [], error: error instanceof Error ? error.message : 'Unknown error' },
			{ status: 500 },
		);
	}
}
