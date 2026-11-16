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
  "passenger":{"id":"<stable-id>","username":null,"authMethod":"phone"}
}
```

Existing active, already verified phone identities reuse the same Passenger ID.
An unverified administrative phone assignment is never automatically linked
after OTP verification. The existing `/passenger/session` returns the database
username where one exists and includes `authMethod: "phone"` for a phone login.
The Passenger JWT remains a 12-hour access token in this stage.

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

## Session renewal and phone reassignment

The 12-hour Passenger JWT is deliberately not made permanent. Long-lived login
needs a separate refresh-token stage: opaque random refresh token, only its
SHA-256/HMAC digest stored in PostgreSQL, token family and device/session IDs,
atomic one-time rotation, reuse-triggered family revocation, logout/revoke
operations, and secure Flutter storage. Proposed contract is
`POST /passenger/session/refresh` with a refresh token and a response containing
a new 12-hour access JWT plus a rotated refresh token. Product approval is still
needed for refresh lifetime and the absolute session cap (suggested 30-day
sliding lifetime with a 90-day absolute cap); this stage does not implement it.

An active verified number restores only the Passenger row currently linked to
it. Verification never transfers a prior account's ride history based on an
old phone audit entry. After an administrator unlinks or reassigns a number,
the next verification may create a separate Passenger identity; recovery of the
former profile needs an explicit, separately authenticated recovery policy.

## Migration and test status

`migrations/027_passenger_phone_only_sms_auth.sql` is new and unapplied. It
allows phone-only rows without fake credentials and adds challenges, persistent
HMAC rate buckets, and verification audit. DB tests require explicit
`CITY6_TEST_DB_PORT=5433`, `CITY6_TEST_DB_NAME=city6_test` (the test code fixes
the database name), and test-only credentials. No test operation uses port 5432.
