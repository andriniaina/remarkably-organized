import { json } from '@sveltejs/kit';
import { readTokens } from '$lib/server/google-auth';

/** Reports whether a Google calendar consent token is available on this server. */
export async function GET() {
	const tokens = await readTokens().catch(() => undefined);
	return json({ authorized: !!tokens?.refresh_token });
}
