# Admin Authentication API

This document describes the Backend-owned authentication contract for the
private City6 Admin interface. It does not describe or enable any Driver or
Passenger authentication path.

## Network and configuration

`/admin/v1` is available only when all Admin security settings are valid. A
configuration error disables this namespace with `503`; legacy Backend routes
continue to use their existing handler and CORS policy.

Local development uses `CITY6_ADMIN_NETWORK_MODE=loopback`, an exact loopback
origin in `CITY6_ADMIN_ALLOWED_ORIGINS`, and a separate stable
`CITY6_ADMIN_CSRF_SECRET` containing at least 32 bytes. The local browser cookie
is `city6_admin_session_local` and is intentionally not marked Secure because
local development uses HTTP on loopback.

Private deployment uses `CITY6_ADMIN_NETWORK_MODE=private`, an explicit list of
RFC1918, IPv6 ULA, or loopback CIDRs in `CITY6_ADMIN_ALLOWED_CIDRS`, exact HTTPS
origins in `CITY6_ADMIN_ALLOWED_ORIGINS`,
`CITY6_ADMIN_COOKIE_SECURE=true`, and a separate CSRF secret. The request's
actual socket peer address is checked. Forwarded headers are never trusted.
There is no public-network bypass. VPN setup is outside this implementation.

Admin CORS is exact-origin, credentialed, and limited to the Admin routes. The
existing Driver and Passenger CORS middleware is unchanged. Admin responses
include `Cache-Control: no-store`; request bodies, passwords, cookies, tokens,
and hashes are not logged.

## Session cookie and CSRF

Login creates a 256-bit random opaque token. Only its SHA-256 digest is stored
in PostgreSQL; the raw token is set in an HttpOnly, SameSite=Strict cookie with
Path `/admin/v1`, no Domain, and Max-Age 31,536,000 seconds. Private mode also
sets Secure and uses the `__Secure-city6_admin_session` cookie name. A valid
session lookup refreshes the 365-day browser cookie and updates `last_seen_at`.
There is no server-side expiry or inactivity timeout. Server sessions remain
valid until explicit logout, password recovery, or administrative revocation.

Login and session restore return a CSRF token derived by HMAC-SHA-256 from the
session token and a separate configured key. The token is returned in JSON,
never the session token. Logout requires `X-CSRF-Token` and an exact allowed
Origin. It revokes only the current session and clears its cookie after the
revocation transaction commits. Password recovery revokes all active sessions.

## Endpoints

### `POST /admin/v1/auth/login`

Request:

```json
{"username":"admin","password":"provided by the operator"}
```

Success is `200`, sets the session cookie, and returns:

```json
{"admin":{"username":"admin"},"csrfToken":"..."}
```

Invalid credentials return `401` with `{"error":{"code":"invalid_credentials"}}`.
Malformed or oversized JSON returns `400` with `invalid_request`.
The JSON body is limited to 16 KiB; the password policy itself has no maximum
length and requires at least six Unicode code points during bootstrap/recovery.

### `GET /admin/v1/auth/session`

Requires the session cookie. A valid session returns `200`, refreshes the
cookie, and returns the same `admin` and `csrfToken` fields as login. An absent,
unknown, or revoked session returns `401` with
`{"error":{"code":"admin_session_invalid"}}`.

### `POST /admin/v1/auth/logout`

Requires the session cookie, exact allowed Origin, and `X-CSRF-Token`. Success
is `204` after the current session revocation and audit record commit; the
cookie is cleared. Invalid or revoked sessions return `401`; missing or invalid
CSRF returns `403` with `csrf_invalid`. A storage failure returns `500` and does
not report success or clear the cookie.

Other stable error codes include `admin_network_forbidden`,
`admin_origin_forbidden`, `admin_auth_unavailable`, `admin_auth_failed`,
`admin_session_unavailable`, and `admin_logout_failed`.

Driver JWTs and Passenger tokens are not accepted as Admin credentials.

## Storage and maintenance

Migration `029_admin_auth_sessions_audit.sql` creates independent tables for
the singleton Admin account, persistent session digests, and audit events. The
application only inserts audit events and has no audit update or cleanup path.
The migration does not alter existing application tables and has not been
applied by this implementation.

Before enabling Admin auth after the migration, the existing Backend database
role must have only the required access: `SELECT`, `INSERT`, and `UPDATE` on
`admin_accounts` and `admin_sessions`; `INSERT` on `admin_audit_events`; and
`USAGE` on the `public` schema and generated audit identity sequence. No role
or grant changes are part of this implementation. Startup checks these
privileges and leaves only the Admin namespace disabled if they are missing.

`bin/admin_auth_maintenance.dart` prepares interactive `bootstrap`, `recover`,
and `revoke SESSION_UUID` operations. It requires explicit loopback database
settings, verifies the connected database identity, asks for a typed target
confirmation, and reads passwords with terminal echo disabled. Passwords are
never accepted as arguments. The tool has not been run and no Admin profile or
credentials have been created.

Example command shape (run only after separate operational approval and after
migration 029 is applied to the intended database):

```powershell
dart run bin/admin_auth_maintenance.dart bootstrap
dart run bin/admin_auth_maintenance.dart recover
dart run bin/admin_auth_maintenance.dart revoke SESSION_UUID
```

Replace `SESSION_UUID` with the exact session id to revoke.

The utility does not default database host, port, name, role, or password.
Required local environment names are `CITY6_ADMIN_DB_HOST`,
`CITY6_ADMIN_DB_PORT`, `CITY6_ADMIN_DB_NAME`, `CITY6_ADMIN_DB_USER`, and
`CITY6_ADMIN_DB_PASSWORD`. The accepted host must be the literal loopback
address `127.0.0.1` or `::1`.
