/**
 * Hostname utility functions for domain-based routing
 * Supports multiple domain configurations for different environments
 */

/**
 * Admin domain configuration
 * Add new admin domains here when switching to a new domain
 */
const ADMIN_DOMAINS = [
	'admin.leviosa.care', // Production
	'admin-staging.leviosa.care' // Staging
];

/**
 * Staff domain configuration
 * Add new staff domains here when switching to a new domain
 */
const STAFF_DOMAINS = [
	'staff.leviosa.care', // Production
	'staff-staging.leviosa.care' // Staging
];

/**
 * Detect if request is from admin subdomain
 * Development: localhost and 127.0.0.1 treated as admin domain for convenience
 * Production: checks against configured admin domains
 */
export function isAdminDomain(hostname: string): boolean {
	// Development mode: localhost always acts as admin domain for testing
	if (hostname.startsWith('localhost') || hostname.startsWith('127.0.0.1')) {
		return true;
	}

	// Check against configured admin domains
	return ADMIN_DOMAINS.includes(hostname);
}

/**
 * Detect if request is from staff subdomain
 * Development: localhost and 127.0.0.1 treated as staff domain for convenience
 * Production: checks against configured staff domains
 */
export function isStaffDomain(hostname: string): boolean {
	// Development mode: localhost always acts as staff domain for testing
	if (hostname.startsWith('localhost') || hostname.startsWith('127.0.0.1')) {
		return true;
	}

	// Check against configured staff domains
	return STAFF_DOMAINS.includes(hostname);
}

/**
 * Cookie domain: none, so every cookie is host-only. Livio's hosts (livio,
 * admin, staff and their staging twins) each keep their own session, and no
 * Livio cookie reaches another app on *.leviosa.care. Login is already per
 * host (the sign-in page redirects to / on the same host).
 *
 * Until 2026-11 this returned '.leviosa.care'; legacy-cookies.ts expires the
 * shared cookies browsers still hold. Kept as a function so every set and
 * delete keeps going through one place.
 */
export function getCookieDomain(_hostname: string): string | null {
	return null;
}

/**
 * Whether the hostname belongs to the staging environment
 */
export function isStagingHost(hostname: string): boolean {
	return (
		hostname === 'staging.leviosa.care' ||
		hostname === 'www.staging.leviosa.care' ||
		hostname === 'admin-staging.leviosa.care' ||
		hostname === 'staff-staging.leviosa.care'
	);
}

/**
 * Return the session cookie name for the given hostname.
 * Staging uses a distinct name: its cookies used to share the
 * `.leviosa.care` domain with production's (now host-only, but kept).
 */
export function getSessionCookieName(hostname: string): string {
	return isStagingHost(hostname) ? 'leviosa_access_token_staging' : 'leviosa_access_token';
}

/**
 * Return the refresh token cookie name for the given hostname (same scoping
 * rationale: a production login must not replace the staging refresh token).
 */
export function getRefreshCookieName(hostname: string): string {
	return isStagingHost(hostname) ? 'leviosa_refresh_token_staging' : 'leviosa_refresh_token';
}

/**
 * Return the CSRF cookie name for the given hostname (same scoping rationale).
 */
export function getCsrfCookieName(hostname: string): string {
	return isStagingHost(hostname) ? 'csrf_token_staging' : 'csrf_token';
}

/**
 * Get the admin URL for the current domain environment
 * Used for redirects after logout, etc.
 */
export function getAdminUrl(hostname: string): string {
	// Localhost: use relative path
	if (hostname.startsWith('localhost') || hostname.startsWith('127.0.0.1')) {
		return '';
	}

	// Staging environment
	if (isStagingHost(hostname)) {
		return 'https://admin-staging.leviosa.care';
	}

	return 'https://admin.leviosa.care';
}

/**
 * Get the staff URL for the current domain environment
 * Used for redirects, links, etc.
 */
export function getStaffUrl(hostname: string): string {
	// Localhost: use relative path
	if (hostname.startsWith('localhost') || hostname.startsWith('127.0.0.1')) {
		return '';
	}

	// Staging environment
	if (isStagingHost(hostname)) {
		return 'https://staff-staging.leviosa.care';
	}

	return 'https://staff.leviosa.care';
}
