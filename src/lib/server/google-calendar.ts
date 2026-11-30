import { env } from '$env/dynamic/private';
import type { CalendarEvent } from '$lib';
import { getAccessToken } from './google-auth';

const CALENDAR_API = 'https://www.googleapis.com/calendar/v3/calendars';

/** A subset of the Google Calendar API's event resource that we rely on. */
interface GoogleEventTime {
	date?: string;
	dateTime?: string;
	timeZone?: string;
}

interface GoogleEvent {
	id?: string;
	summary?: string;
	start?: GoogleEventTime;
	end?: GoogleEventTime;
}

interface GoogleEventsListResponse {
	items?: GoogleEvent[];
	nextPageToken?: string;
	error?: { message?: string; status?: string };
}

/** The calendar id to read. Defaults to the authenticated account's primary calendar. */
function getCalendarID(): string {
	return env.GOOGLE_CALENDAR_ID || 'primary';
}

/** Converts a Google event into the planner's {@link CalendarEvent} shape. */
function toCalendarEvent(item: GoogleEvent): CalendarEvent {
	const name = item.summary || '(No title)';
	if (item.start?.date) {
		// All-day event: `date` is a plain YYYY-MM-DD day in the calendar's timezone.
		const start = Date.parse(`${item.start.date}T00:00:00Z`);
		const end = item.end?.date
			? Date.parse(`${item.end.date}T00:00:00Z`)
			: start + 86400000;
		const days = Math.round((end - start) / 86400000);
		return {
			id: item.id,
			name,
			start: Math.floor(start / 1000),
			duration: days > 1 ? days * 86400 : undefined,
		};
	}

	const start = item.start?.dateTime ? Date.parse(item.start.dateTime) : Date.now();
	const end = item.end?.dateTime ? Date.parse(item.end.dateTime) : start;
	const duration = Math.max(end - start, 0);
	return {
		id: item.id,
		name,
		start: Math.floor(start / 1000),
		// Timed events always carry a duration, even when it spans a full day.
		duration: Math.round(duration / 1000) || undefined,
	};
}

/**
 * Fetches events from the (primary) Google calendar within the [after, before) window,
 * expanding recurring events via `singleEvents=true`.
 */
export async function fetchGoogleCalendarEvents(
	after: number,
	before: number,
): Promise<CalendarEvent[]> {
	const accessToken = await getAccessToken();
	const calendarID = encodeURIComponent(getCalendarID());
	const searchParams = new URLSearchParams({
		timeMin: new Date(after).toISOString(),
		timeMax: new Date(before).toISOString(),
		singleEvents: 'true',
		orderBy: 'startTime',
		maxResults: '2500',
	});

	const events: CalendarEvent[] = [];
	let pageToken: string | undefined;
	do {
		if (pageToken) searchParams.set('pageToken', pageToken);
		const response = await fetch(
			`${CALENDAR_API}/${calendarID}/events?${searchParams.toString()}`,
			{ headers: { Authorization: `Bearer ${accessToken}` } },
		);
		const data = (await response.json()) as GoogleEventsListResponse;
		if (!response.ok) {
			throw new Error(
				`Google Calendar API error: ${data.error?.message || response.status}`,
			);
		}
		for (const item of data.items || []) events.push(toCalendarEvent(item));
		pageToken = data.nextPageToken;
	} while (pageToken);

	return events.sort((a, b) => a.start - b.start);
}
