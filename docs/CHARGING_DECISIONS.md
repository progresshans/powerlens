# How PowerLens interprets charging decisions

A Mac can have a configured Charge Limit, a different temporary charging schedule and a battery supplying power while plugged in. PowerLens keeps all three observations separate. It never changes the charging settings. See [Apple’s guide to Optimized Battery Charging and Charge Limit](https://support.apple.com/en-us/102338) for the user-facing controls.

## What macOS reports

The public [IOKit charging flag](https://developer.apple.com/documentation/iokit/kiopsischargingkey) answers whether the battery is charging. On supported systems PowerLens can also read PowerUI's current action. PowerUI is a private framework and its names and signatures can change.

This table lists the 19 names observed with the PowerUI state formatter on macOS 27.2.1. The numbers are examples from that version. The app asks the running framework to name its current state and interprets that name. A listed name means the formatter knows it. It does not establish that every Mac can enter that state.

| Example code | PowerUI name | Explanation when consistent with the measurements |
| --- | --- | --- |
| 0 | `Undefined` | No decision available. Check independent settings and measurements. |
| 1 | `NotEngaged` | No active management reported. Discard an earlier managed action. |
| 2 | `ChargingToFull` | Charging toward full. |
| 3 | `ChargingToFullDueToUserOverride` | Charging in response to a user request. |
| 4 | `ChargingToFullAfterEngagement` | Charging resumed after a delay. |
| 5 | `ChargingToOBC` | Charging on the optimized schedule. |
| 6 | `PausedForOBC` | Optimized Battery Charging paused charging. |
| 7 | `CloakingForOBC` | Optimized Battery Charging is managing the connection. |
| 8 | `DischargingToOBC` | macOS is deliberately using battery power before resuming the optimized schedule. |
| 9 | `ChargingToOptimzedLimit` | Charging toward a limit selected by macOS. |
| 10 | `PausedForOptimzedLimit` | Charging paused for that optimized limit. |
| 11 | `CloakingForOptimzedLimit` | macOS is managing an optimized limit. |
| 12 | `DischargingToOptimzedLimit` | Using battery power to approach an optimized limit. |
| 13 | `ChargingToMCL` | Charging toward the selected manual limit. |
| 14 | `PausedForMCL` | Charging paused for the manual limit. |
| 15 | `CloakingForMCL` | The selected limit is being managed. |
| 16 | `DischargingToMCL` | Using battery power to approach the selected limit. |
| 17 | `NotEngagedButPrimedForChargeLimit` | A limit may apply later. No active intervention is reported. |
| 18 | `ChargingUpForGauging` | Charging to improve the battery level estimate. |

PowerUI spells `Optimzed` this way on the observed OS. PowerLens accepts the corresponding `Optimized` spellings too. The physical meaning of `Cloaking` is undocumented, so PowerLens shows only the management reason. Cloaking alone cannot explain a power shortfall.

## Evidence and fallback

- While connected to external power, the existing PowerUI client queries `smartChargingUIState:chargeLimit:chargingOverrideAllowed:withError:`. `PowerUISmartChargeUtilities.stringForSmartChargingUIState:` supplies the name. The app validates the Objective-C receiver, dispatch, return type and argument types before calling either method.
- The configured limit comes from the manual limit query. The action query's separate limit field can be 100 while a lower manual limit is active. PowerLens uses that field only for an optimized-limit action and only in the range 1–99.
- During an optimized delay, an optional `fullChargeDeadline:` can supply a **completion estimate**. The start of charging remains unknown. Expired estimates and dates more than seven days away are omitted. PowerLens never derives an exact schedule from system logs, calendar entries or user activity.
- A fresh decision takes precedence over percentage and idle-adapter heuristics. The measured power diagram stays independent. Conflicting flow, charging in the opposite direction or clear evidence of an adapter at capacity prevents an incorrect managed explanation. A real shortfall can still trigger a warning.
- While the same pause or discharge is still reported, a flow that disagrees for less than 15 seconds leaves the explanation in place. If the battery starts charging, the wait is 6 seconds. A different report takes effect at once, and a shortfall is confirmed as quickly as without a report.
- If an action read fails, the last decision can bridge up to 15 seconds from the first failure under the same policy. A different limit, a disconnect, a long gap or a fresh answer invalidates the previous decision. Unrecognized names and `Undefined` fall back to independent evidence, never to a guessed number or a substring match.
- Without the new interface the app still checks the configured limit, the optimized charging flag and physical measurements. A limit alone cannot explain discharging below that limit. PowerUI observations are live only and are excluded from saved history and exports.

The macOS 26.7.3 CI images exposed the decision and deadline methods but lacked the state-name method. The macOS 27.0.1 CI image exposed all three. These are static checks on virtual machines. When names are unavailable, PowerLens avoids guessing the numeric mapping. If PowerUI independently confirms optimized charging and the measured flow supports a delay, a valid completion estimate can still be displayed. The clock badge is reserved for a directly reported optimized delay.

## Alerts and checks

A confirmed shortfall updates the app immediately. A second power banner requires 30 minutes without a confirmed shortfall in the running app. This covers both a continuous shortfall and one that briefly disappears as sensors update. Temperature and battery health alerts keep separate timers. An increase from a warm battery to a hot one is delivered immediately. No notification history is written by PowerLens.

The macOS 26 and 27 profiles check the three optional selectors independently. The test suite also checks the host formatter for unreviewed names in the range 0–255 when it is available. This bounded check does not guarantee coverage of every future OS value. The production app queries only the current state. When a new name appears, check its meaning against physical measurements and add a mapping, transition tests, localized copy and a row here.

See the [reader](../Sources/PowerLens/PowerUIChargingDecisionQuery.swift), [name mapping](../Sources/PowerLens/ChargingDecision.swift), [power state resolver](../Sources/PowerLens/PowerStateResolver.swift), [decision tests](../Tests/PowerLensTests/ChargingDecisionTests.swift) and [notification tests](../Tests/PowerLensTests/DiagnosticsNotificationPlannerTests.swift).
