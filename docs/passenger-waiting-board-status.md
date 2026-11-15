# Passenger ride waiting-board status

`GET /rides/{rideId}` includes the following fields:

| Field | Type | Meaning |
| --- | --- | --- |
| `waitingBoardEnteredAt` | ISO-8601 UTC string or `null` | First persisted time the ride entered `waitingForVehicle`. PostgreSQL sets it. |
| `waitingWarningAt` | ISO-8601 UTC string or `null` | `waitingBoardEnteredAt` plus five minutes. |
| `waitingWarningRequired` | boolean | `true` only while the ride is still `waitingForVehicle` and server time is at or after `waitingWarningAt`. This is a warning only; it does not cancel the ride. |
| `cancellationReason` | string or `null` | `customer_cancelled`, `no_vehicle_found`, or `null` when the cause is not established (including legacy rows). |

Passenger should use `waitingWarningRequired` when displaying the warning and
continue polling the ride status normally. A ride accepted before the warning
boundary has `waitingWarningRequired: false`. Repeated GET requests do not
change the persisted entry time or create additional state.

The separate automatic expiry remains server-side: an eligible, unaccepted
`waitingForVehicle` ride is cancelled after 30 minutes from `requestedAt`.
The resulting API status is `cancelled` with
`cancellationReason: "no_vehicle_found"`. Customer cancellation is reported as
`cancellationReason: "customer_cancelled"`. Existing rows whose cause cannot
be proven retain a `null` reason.
