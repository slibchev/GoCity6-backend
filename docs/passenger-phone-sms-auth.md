# Passenger phone-only SMS authentication (Backend Stage 1)

This stage keeps `/passenger/login` available for existing username/password
profiles and adds phone-only sign-in through Twilio Verify V2. It does not
change Passenger Flutter or the live database. Apply migration 027 only after a
separate approval; it has not been applied by this implementation task.

## Phone rules

- The client sends one international number, such as `+359...` or `00359...`.
- Backend normalizes common spaces, dots, hyphens, and parentheses to E.164.
- A missing international prefix is rejected; Backend never assumes Bulgaria.
- Metadata validates the full number and resolves its ISO region. The allowlist
  is the 27 EU members plus `NO`, `IS`, `US`, and `CA`.
- For `+1`, the full number is parsed; Puerto Rico, Bahamas, and other NANP
  regions are rejected unless their resolved region is explicitly allowed.
- Only metadata types `mobile` and `fixedLineOrMobile` are accepted. The latter
  is used where numbering metadata cannot distinguish mobile from fixed line.
  Metadata cannot prove that a particular number is active or SMS reachable;
  Twilio Verify remains the delivery authority.

## API

### `POST /passenger/phone-verifications`

Request:

```json
{"phoneNumber":"+359888123456"}
```

Accepted response (`202`):

```json
{
  "challengeId":"<uuid>",
  "status":"accepted",
  "maskedPhone":"••••56",
  "expiresInSeconds":600,
  "resendAfterSeconds":60
}
```

The response is intentionally generic for new, existing, administratively
restricted, and disabled identities. A restricted, disabled, or administratively
assigned-but-unverified phone is not sent an SMS. The same generic response
prevents account enumeration. Twilio errors return `503`; invalid phone input
returns `400`; abuse limits return `429`.

### `POST /passenger/phone-verifications/{challengeId}/resend`

No request body is needed. Returns the same accepted response shape. Resend is
allowed after 60 seconds, no more than three sends per challenge. Twilio Verify
may resend the same OTP while its standard 10-minute verification is valid; the
API does not promise a new code.

### `POST /passenger/phone-verifications/{challengeId}/verify`

Request:

```json
{"code":"123456"}
```

Successful response (`200`):

```json
{
  "token":"<Passenger JWT>",
  "tokenType":"Bearer",
  "expiresInSeconds":43200,
  "refreshToken":"<opaque refresh token>",
  "passenger":{"id":"<stable-id>","username":null,"authMethod":"phone"}
}
```

Existing active, already verified phone identities reuse the same Passenger ID.
An unverified administrative phone assignment is never automatically linked
after OTP verification. The existing `/passenger/session` returns the database
username where one exists and includes `authMethod: "phone"` for a phone login.
The Passenger JWT remains a 12-hour access token. A successful legacy
username/password login returns the same response fields plus a refresh token;
the Passenger identity fields and existing access-token behavior remain
compatible. New access tokens bind to a server-side session. Older Passenger
JWTs without a session claim remain accepted until they expire, subject to the
current account and phone policy checks.

Invalid, expired, restricted, disabled, consumed, or conflicting challenges
fail generically (`401` or `404`). `429` indicates persistent rate limiting;
`503` indicates provider or persistence uncertainty. OTPs are never stored in
City6, and successful challenge rows immediately release their raw phone field;
the verification audit keeps only keyed HMAC digests.

## Rate and replay controls

The initial conservative limits are 3 SMS starts/resends per phone-hour, 8 per
phone-day, 12 per IP-hour, 60 per IP-day, and 500 starts/resends globally per
hour. Code checks use separate buckets: 10 per phone-hour, 20 per phone-day,
60 per IP-hour, 300 per IP-day, and 2,000 globally per hour. Each challenge
allows at most five checks. IP identity uses the socket peer address; untrusted
`X-Forwarded-For` headers are ignored. Counts and cooldowns use PostgreSQL time.
`CITY6_PHONE_RATE_LIMIT_SECRET` must be a stable random value of at least 32
characters; rotating it resets the effective HMAC bucket identities.

## Twilio configuration

Set these only in the protected Backend environment:

- `CITY6_SMS_PROVIDER=twilio` (or leave unset for the Twilio adapter)
- `TWILIO_API_KEY_SID`
- `TWILIO_API_KEY_SECRET`
- `TWILIO_VERIFY_SERVICE_SID`
- `CITY6_PHONE_RATE_LIMIT_SECRET`

No credentials are committed. Without complete configuration, SMS auth returns
`503`; it never falls back to Mock. Configure Twilio Verify country permissions,
SMS Fraud Guard, and service-level rate limits before public activation.

## Isolated mock setup and the two existing test profiles

The HTTP server selects Mock only when all of these are true: PostgreSQL storage,
database exactly `city6_test`, port exactly `5433`,
`CITY6_SMS_PROVIDER=mock`, and both test-only HMAC secrets are present:

- `CITY6_PHONE_RATE_LIMIT_SECRET`
- `CITY6_TEST_SMS_MOCK_SECRET`

Mock codes are derived per phone and challenge with HMAC; there is no universal
OTP and no HTTP debug endpoint. To connect Passenger 1 and Passenger 2 in the
isolated database, set the test-only variables
`CITY6_TEST_PASSENGER_1_PHONE` and `CITY6_TEST_PASSENGER_2_PHONE`, then run:

```powershell
dart run tool/link_test_passenger_phone_profiles.dart
```

The tool refuses any database other than loopback `city6_test:5433`, requires
the existing usernames `city6_passenger_01` and `city6_passenger_02`, preserves
their IDs, usernames, password hashes, status, rides, and history, and only
fills currently empty phone fields. It writes the existing phone-identity audit.
It is not run as part of this change. For local app verification, obtain the
challenge ID from the start response and run the CLI helper in an environment
with `CITY6_DB_NAME=city6_test`, `CITY6_DB_PORT=5433`,
`CITY6_SMS_PROVIDER=mock`, `CITY6_TEST_DB_PORT=5433`, test-only database
credentials, and `CITY6_TEST_SMS_MOCK_SECRET` set:

```powershell
dart run tool/passenger_test_sms_code.dart <challengeId>
```

The CLI reads the associated phone from the persisted challenge, checks that
the database is `city6_test:5433`, and prints the one-challenge test code only
to the local terminal. Phone numbers are not command-line arguments; neither
phone numbers nor codes are written to Backend logs or returned by the API.

## Long-lived sessions and API

Migration 028 adds durable Passenger sessions. Access JWTs last 12 hours; the
opaque refresh token has no idle/absolute expiry of its own and is revoked by
logout, inactivity expiry, or detected old-generation replay. A separately
protected server secret `CITY6_PASSENGER_REFRESH_SECRET` is required in the
Backend environment and must be at least 32 characters. Keep it stable and back
it up securely: changing it makes stored refresh-token digests unverifiable.
The code derives separate HMAC domains for refresh-token digests and rotated
successors. Neither plaintext refresh tokens nor OTP codes are stored.

### `POST /passenger/session/refresh`

Request:

```json
{"refreshToken":"<current opaque token>","refreshRequestId":"<client UUID>"}
```

Success (`200`) returns the same token response shape as login, including a new
12-hour access JWT and the rotated refresh token. The client must persist one
`refreshRequestId` with the old refresh token before sending the request. If
the HTTP reply is lost, it retries the exact same request body. The backend
reconstructs the same successor from the old token, request ID, session
generation, and server HMAC key, so it can return the same refresh token
without persisting plaintext. A different request ID for an already consumed
token conflicts; the client must not invent a new ID on retry. The immediate
previous generation is retained for this one idempotent retry window. Replay of
an older generation revokes the session. The refresh token remains a bearer
credential, so the client must keep it in OS-protected storage and remove it
after logout.

### `POST /passenger/session/logout`

Request: `{"refreshToken":"<current token>"}`. Success (`200`) is
`{"loggedOut":true}` and is idempotent. It revokes the token's session; access
JWTs carrying that session ID stop working immediately. Legacy JWTs without a
session ID remain valid only until their original short expiry.

### `POST /passenger/session/activity`

Requires `Authorization: Bearer <access JWT>`.

```json
{"eventId":"<client UUID>","activityType":"interaction"}
```

`activityType` is `interaction` or an explicit app `foreground` event. Success
is `{"recorded":true,"duplicate":false}`; reusing the same event ID and
payload returns `duplicate:true`. GET/polling, session restoration, login
refresh, and technical background work do not advance meaningful activity.
Clients should send this operation only for genuine user engagement, not for
periodic foreground checks.

### Six-calendar-month inactivity

The six-month deadline is calculated from the last meaningful activity using
server UTC time and calendar-month arithmetic (clamped to the last valid day of
the target month). Login, successful SMS verification, explicit activity, and
session restoration all check the deadline. All authenticated API identity
resolution checks it before accepting a session, so an account is rejected at
the deadline even if the cleanup worker has not run. Refresh, polling, and
technical requests do not move the deadline. A startup cleanup scan and a
five-minute worker batch provide eventual database cleanup; enforcement does
not depend on that worker.

On inactivity expiry, the Passenger is marked disabled, sessions are revoked,
and `phone_e164`/`phone_verified_at` are cleared. The Passenger ID, rides, and
ride history are preserved. A later OTP verification may create a new Passenger
ID for the released number; it does not transfer the older ID's rides. Recovery
of that old identity requires a separate policy. A recycled mobile number can
be reassigned by a carrier, so ownership of the number at a later date does not
prove ownership of the former profile. This account-recovery risk must be
resolved before public launch.

The phone field is removed from the expired profile and resolved SMS challenge
rows. The following existing records may still retain full E.164 numbers:
active administrative phone restrictions (needed to prevent restriction
evasion), `passenger_phone_restriction_audit`, and
`passenger_phone_identity_audit`. SMS verification audit and activity/session
tables store keyed phone digests or IDs rather than full phone values. These
exceptions need a documented legal retention period, access controls, and a
future auditable purge/retention procedure; this migration does not erase those
records.

## Migration and test status

`migrations/027_passenger_phone_only_sms_auth.sql` allows phone-only rows
without fake credentials and adds challenges, persistent HMAC rate buckets,
and verification audit. `migrations/028_passenger_long_lived_sessions_and_inactivity.sql`
adds refresh sessions, idempotent rotation history, activity timestamps and
events, and inactivity lifecycle fields. Apply migration 028 after 027. DB tests require explicit
`CITY6_TEST_DB_PORT=5433`, `CITY6_TEST_DB_NAME=city6_test` (the test code fixes
the database name), and test-only credentials. No test operation uses port 5432.
