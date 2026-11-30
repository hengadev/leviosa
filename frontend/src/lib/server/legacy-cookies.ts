/**
 * Transition from the shared `.leviosa.care` cookies to host-only cookies.
 *
 * Until 2026-11, every cookie was set with `Domain=.leviosa.care`, so Livio's
 * session tokens were sent to every *.leviosa.care host, including other
 * apps on the domain (projet.leviosa.care…). Cookies are now host-only
 * (getCookieDomain). Browsers still hold the old shared cookies, and would
 * send them next to the new host-only ones under the same names, so every
 * response to a request that carries one of these names also expires the
 * shared copy. A host-only cookie is a different cookie for the browser:
 * expiring the shared one never touches it.
 *
 * The expiry is appended to the finished response, outside SvelteKit's
 * cookie store: there, a pending delete of the shared cookie would hide a
 * host-only token refreshed in the same request (same name, same path).
 *
 * Effect: each signed-in user is signed out at most once.
 * Remove this module once every shared cookie has expired: 30 days after
 * the deploy covers the refresh token (7 days by default; check the
 * refresh_token_duration setting before removing it).
 */

export const LEGACY_SHARED_COOKIE_DOMAIN = '.leviosa.care';

export const LEGACY_SHARED_COOKIE_NAMES = [
	'leviosa_access_token',
	'leviosa_refresh_token',
	'leviosa_access_token_staging',
	'leviosa_refresh_token_staging',
	'reg_general',
	'reg_address'
] as const;

/** Cookie names in a request's Cookie header. */
function cookieNames(cookieHeader: string | null): Set<string> {
	const names = new Set<string>();
	for (const part of (cookieHeader ?? '').split(';')) {
		const eq = part.indexOf('=');
		const name = (eq === -1 ? part : part.slice(0, eq)).trim();
		if (name) names.add(name);
	}
	return names;
}

/**
 * The Set-Cookie values that expire the shared copies of the cookies this
 * request carries. None outside leviosa.care (localhost) or when the
 * request carries none of the names.
 */
export function legacyCookieExpiries(hostname: string, cookieHeader: string | null): string[] {
	if (hostname !== 'leviosa.care' && !hostname.endsWith('.leviosa.care')) return [];
	const present = cookieNames(cookieHeader);
	return LEGACY_SHARED_COOKIE_NAMES.filter((name) => present.has(name)).map(
		(name) =>
			`${name}=; Domain=${LEGACY_SHARED_COOKIE_DOMAIN}; Path=/; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Secure; HttpOnly; SameSite=Lax`
	);
}

/** The response with the expiries appended (a copy when its headers are immutable). */
export function withLegacyCookiesExpired(response: Response, expiries: string[]): Response {
	if (expiries.length === 0) return response;
	try {
		for (const value of expiries) response.headers.append('set-cookie', value);
		return response;
	} catch {
		// Responses passed through from fetch() have immutable headers.
		const copy = new Response(response.body, response);
		for (const value of expiries) copy.headers.append('set-cookie', value);
		return copy;
	}
}
