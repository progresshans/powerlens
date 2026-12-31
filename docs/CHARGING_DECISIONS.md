# How PowerLens interprets charging decisions

A Mac can have a configured Charge Limit, a different temporary charging schedule and a battery supplying power while plugged in. PowerLens keeps all three observations separate. It never changes the charging settings. See [Apple’s guide to Optimized Battery Charging and Charge Limit](https://support.apple.com/en-us/102338) for the user-facing controls.

## What macOS reports

The public [IOKit charging flag](https://developer.apple.com/documentation/iokit/kiopsischargingkey) answers whether the battery is charging. On supported systems PowerLens can also read PowerUI's current action. PowerUI is a private framework and its names and signatures can change.

This table lists the 19 names observed with the PowerUI state formatter on macOS 27.2.1. The numbers are examples from that version. The app asks the running framework to name its current state and interprets that name. A listed name means the formatter knows it. It does not establish that every Mac can enter that state.

**Apple** means the [Apple guide](https://support.apple.com/en-us/102338) describes this behavior. The private names and numeric values come from PowerUI. **One Mac** means the action was observed on a single physical Mac. **Name only** means only the formatter supplied that name. The descriptions for those entries are provisional.

| Example code | PowerUI name | Explanation when consistent with the measurements | Evidence |
| --- | --- | --- | --- |
| 0 | `Undefined` | No decision available. Check independent settings and measurements. | Name only |
| 1 | `NotEngaged` | No active management reported. Discard an earlier managed action. | One Mac |
| 2 | `ChargingToFull` | Charging toward full. | Name only |
| 3 | `ChargingToFullDueToUserOverride` | Charging or fully charged in response to a user request. | Apple |
| 4 | `ChargingToFullAfterEngagement` | Charging resumed after a delay. | Name only |
| 5 | `ChargingToOBC` | Charging on the optimized schedule. | Name only |
| 6 | `PausedForOBC` | Optimized Battery Charging paused charging. | Apple, One Mac |
| 7 | `CloakingForOBC` | Optimized Battery Charging is managing the connection. | Name only |
| 8 | `DischargingToOBC` | macOS is deliberately using battery power before resuming the optimized schedule. | One Mac |
| 9 | `ChargingToOptimzedLimit` | Charging toward a limit selected by macOS. | Name only |
| 10 | `PausedForOptimzedLimit` | Charging paused for that optimized limit. | Name only |
| 11 | `CloakingForOptimzedLimit` | macOS is managing an optimized limit. | Name only |
| 12 | `DischargingToOptimzedLimit` | Using battery power to approach an optimized limit. | Name only |
| 13 | `ChargingToMCL` | Charging toward the selected manual limit. | Apple, One Mac |
| 14 | `PausedForMCL` | Charging paused for the manual limit. | Apple, One Mac |
| 15 | `CloakingForMCL` | The selected limit is being managed. | One Mac |
| 16 | `DischargingToMCL` | Using battery power to approach the selected limit. | One Mac |
| 17 | `NotEngagedButPrimedForChargeLimit` | A limit may apply later. No active intervention is reported. | Name only |
| 18 | `ChargingUpForGauging` | Charging to improve the battery level estimate, or fully charged for that check. | Apple |

PowerUI spells `Optimzed` this way on the observed OS. PowerLens accepts the corresponding `Optimized` spellings too. The physical meaning of `Cloaking` is undocumented, so PowerLens shows only the management reason. Cloaking alone cannot explain a power shortfall. With a 90% limit and 84–89% battery level, `CloakingForMCL` was observed 12 times on one Mac. The battery supplied power in six observations and charged in the other six. PowerLens uses the measured direction.

## Evidence and fallback

- While connected to external power, the existing PowerUI client queries `smartChargingUIState:chargeLimit:chargingOverrideAllowed:withError:`. `PowerUISmartChargeUtilities.stringForSmartChargingUIState:` supplies the name. The app validates the Objective-C receiver, dispatch, return type and argument types before calling either method.
- The configured limit comes from the manual limit query. The action query's separate limit field can be 100 while a lower manual limit is active. PowerLens uses that field only for an optimized-limit action and only in the range 1–99.
- During an optimized delay, an optional `fullChargeDeadline:` can supply a **completion estimate**. The start of charging remains unknown. Expired estimates and dates more than seven days away are omitted. PowerLens never derives an exact schedule from system logs, calendar entries or user activity.
- Use the current named action first. If a manual or optimized discharge target is above the measured battery level, discard both the explanation and its warning suppression. The configured limit is separate from the optimized target. Discharging to the optimized charging schedule has no reported percentage goal.
- A reported or inferred discharge can suppress a shortfall only when input is at most 2 W or unreadable. This threshold is a PowerLens heuristic. Missing input alone cannot establish a managed discharge. A working adapter can still fall short with optimized charging active or the battery above its limit. The diagram always follows the latest physical measurements.
- Drop a reported discharge immediately if the battery starts charging or a working adapter needs battery assistance. A brief calm reading can keep the explanation for up to 15 seconds. Light battery use with a resting adapter keeps the connected badge and plug icon.
- A reported pause can survive a brief load spike for 15 seconds. To end it by charging, require 6 consecutive seconds of charge flow starting with the first charging observation. A different action takes effect immediately.
- At 100% with a resting battery, keep the reason for a charge requested by the user or a charge to check the battery level. Only a lower known user limit appears in the explanation of returning from a check. There is no estimate of when the check will end. A brief discharge can keep the completed explanation for 15 seconds without delaying a warning. Above a configured limit, battery use with a resting adapter indicates a return toward that limit even if the full charge action remains.
- If an action read fails, the last decision can bridge up to 15 seconds from the first failure under the same policy. A different limit, a disconnect, a long gap or a fresh answer invalidates the previous decision. Unrecognized names and `Undefined` fall back to independent evidence, never to a guessed number or a substring match.
- Without the new interface the app still checks the configured limit, the optimized charging flag and physical measurements. A limit alone cannot explain discharging below that limit. PowerUI observations are live only and are excluded from saved history and exports.

The macOS 26.7.3 CI images exposed the decision and deadline methods but lacked the state-name method. The macOS 27.0.1 CI image exposed all three. These are static checks on virtual machines. When names are unavailable, PowerLens avoids guessing the numeric mapping. If PowerUI independently confirms optimized charging and the measured flow supports a delay, a valid completion estimate can still be displayed. The clock badge is reserved for a directly reported optimized delay.

## Alerts and checks

Battery assistance must persist for 15 seconds with at least 6 seconds of corroborating shortfall evidence. A managed discharge must continue for 6 seconds to clear pending evidence or a confirmed warning. During recovery, the warning retains the confirmed readings and hides any competing explanation of deliberate discharge.

A change of power source or wake from sleep cancels a power banner still waiting on authorization. This consumes no cooldown and leaves temperature and battery health alerts pending. A second power banner requires 30 minutes without a confirmed shortfall in the running app, including across charger changes. A change from warm to hot can alert immediately. PowerLens keeps the notification timers in memory.

The macOS 26 and 27 profiles check the three optional selectors independently. The test suite also checks the host formatter for unreviewed names in the range 0–255 when it is available. This bounded check does not guarantee coverage of every future OS value. The production app queries only the current state. When a new name appears, check its meaning against physical measurements and add a mapping, transition tests, localized copy and a row here.

See the [reader](../Sources/PowerLens/PowerUIChargingDecisionQuery.swift), [name mapping](../Sources/PowerLens/ChargingDecision.swift), [power state resolver](../Sources/PowerLens/PowerStateResolver.swift), [decision tests](../Tests/PowerLensTests/ChargingDecisionTests.swift) and [notification tests](../Tests/PowerLensTests/DiagnosticsNotificationPlannerTests.swift).
