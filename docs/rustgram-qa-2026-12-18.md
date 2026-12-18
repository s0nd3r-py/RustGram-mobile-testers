# RustGram device QA — 2026-12-18

Status: baseline collected; [draft fix PR #22](https://github.com/s0nd3r-py/RustGram-Android/pull/22)
is available. [Combined build 50294235511](https://github.com/s0nd3r-py/RustGram-Android/actions/runs/50294235511)
targets `84d8225a3df3edc8bc31598e787e4ac44801147c`; matching device acceptance remains pending.

[Baseline run 50278373589](https://github.com/s0nd3r-py/RustGram-mobile-testers/actions/runs/50278373589)
launched 20 separate API 34 Google APIs x86_64 emulators, using ARM64 translation.
These were deterministic instrumentation scenarios, not successful model-driven testers.
OmniAI requests from the hosted runners returned HTTP 403, `region_unavailable`.

The APK came from CI run `50158485365`, re-signed with a disposable instrumentation key.
Earlier versions of this report incorrectly identified it as published build-269;
the prepare log's `APP_RUN=50158485365` establishes the actual input.
Its tested SHA256 was `4b9e13f7236e5c998aaf80fc5eaad9981b67b6dc45615571c7d0960ade15721a`.
The probe SHA256 was `9e85c7cc4a5f728578bd497ea40549ee98777f30030f7e2e92ea1806d94ebe64`.
Workflow revision: `008f473af1d9ecfc3ca2bd4c717b7fb0a4f6d79c`.
Each scenario attempted six repeated visits with navigation, screenshots and scrolling.
Emulators were firewalled; fixtures contained fictional users and local messages.
This does not establish authenticated Telegram or RustGram worker behavior.

| Outcome | Lanes | Evidence and interpretation |
| --- | --- | --- |
| Passed | 1 settings, 6 folders, 11 chat preferences, 13 banner/activity, 18 chat, 20 sheets | Explicit `qa-lane-N-passed` result; six visits completed. |
| Probe reflection failure | 2 chat settings, 7 sessions | `NoSuchFieldException` for constants removed by R8. |
| Incomplete fixture | 12 profile preferences | Null current user when production UI reads `User.premium`. |
| Preview initialization failure | 16 theme picker | Main-thread NPE in `ChatMessageCell` through `ThemePreviewMessagesCell`; probe omitted chat resource initialization. Rerun must confirm the repair. |
| External input obstruction | 4 notifications, 10 appearance | Input targeted the system NexusLauncher ANR dialog, UID 1000. |
| Unresolved assertion | 15 plugins | Visible-content assertion failed. Preserve assertion and collect pre-failure screenshot/state diagnostics. |
| Device transport lost | 3 privacy, 5 storage, 8 power, 9 language, 14 engine, 17 profile, 19 dialogs | Exit 255, `adb: device offline`, then host emulator console connection refused. No RustGram fatal exception established in retained logs. Lane 8 also encountered the launcher ANR. |

Artifacts named `device-N-area` contain screenshots, instrumentation output,
logcat, exit information and available recordings. Missing/truncated evidence
must remain a coverage gap. Post-exit frame dumps did not establish usable
performance measurements; no FPS or latency improvement is claimed.

Source fixes are on [RustGram's omos/qa-hardening branch](https://github.com/s0nd3r-py/RustGram-Android/tree/omos/qa-hardening).
First batch `bc0ddff68` addresses deleted-message reactions, style/glass policy,
profile label measurement, launcher icon selection and support-screen rows.
[Build 50278594505](https://github.com/s0nd3r-py/RustGram-Android/actions/runs/50278594505)
passed host verification but initially stopped before app compilation because
the public SIMDe clone returned HTTP 403 in the arm64 native job. The same run's
arm32 job fetched that dependency successfully; the retry completed successfully.

Second batch `6fb2c72e7065c420d60da8570405d9748008f477` adds cache-before-notify
activity refresh, scoped delayed detection, permission-return refresh, profile
mask/avatar/gift corrections and coordinated Material sheet dismissal.
Focused host checks passed, including 20,685 banner composition assertions and
compiled choice-sheet lifecycle replay. These do not prove Android rendering.
[Matching build 50283136958](https://github.com/s0nd3r-py/RustGram-Android/actions/runs/50283136958)
completed successfully. It predates the toolbar/activity redesign and the QA
branch's probe-preservation rule, so a new build is required for device acceptance.

[Baseline rerun 50283136828](https://github.com/s0nd3r-py/RustGram-mobile-testers/actions/runs/50283136828)
used the second batch's repaired probe with published build-269. All 20 jobs
failed; observed instrumentation output reports `ClassNotFoundException` for
`org.telegram.ui.ActionBar.BaseFragment` before screen coverage. APK/probe
compatibility failed because public build-269 does not retain that reflection
target. The earlier baseline used a different CI artifact. Newer QA-branch
builds also needed inclusion in the workflow's disposable probe-preservation
condition. Both input selection and that condition are now corrected; no
runtime probe workaround is needed. This is not evidence of 20 app crashes.
The workflow records the exact source SHA. Updated isolation preserves only root adbd TCP
replies while rejecting other outbound traffic; fixture repairs address R8
constants, current-user prerequisites and preview resources. The incompatible
APK prevented this rerun from validating those repairs. Future runs require `app_run` from a
successful compatible CI build, record its source and DEX hashes, and reject a
missing BaseFragment target during preparation before starting 20 emulators.

Visual inspection of 15 baseline screenshots confirmed iOS settings rows
crossing the fixed title/back-button area while scrolling (lane 11, pass 6,
scroll 1 and 3); a narrow repair now passes extracted drawing-geometry checks,
with Android rendering still pending. The banner/activity hierarchy has also
been refined with a compact preview and separate activity-source groups; its
Java syntax passes, while Android measurement remains pending. Material choice stills
showed rounded bottom selection clipping, but cannot establish transient pressed
states or animation quality.

Third batch `ab5bc063a1fd1fb8159a7d39a831b45ff2b84ba1` contains that toolbar fix,
the banner/activity redesign, CI regression wiring and disposable probe preservation.
The extracted production toolbar methods pass 18 inset/row/overscan geometries
per screen, with both previous inherited drawing paths independently rejected.
Java 17 syntax checks pass for all three UI files. Both changed workflows parse;
110 shell blocks and eight embedded Python programs pass syntax checks. Preview
WRAP_CONTENT binding and dependent-row rebuilding were traced through the actual
adapter. These checks do not establish Android rendering or complete symbol resolution.
No Android device was connected at final host verification.

Build `50289398929` passed the presence regression but failed compiling the
choice-sheet syntax helper: it assumed Gradle's relocated IntelliJ packages,
whereas CI uses the standalone Kotlin distribution's original package names.
The helper now detects the available package layout. The full syntax check and
seven lifecycle groups pass with both Gradle embedded Kotlin 2.0.21 and the
official standalone Kotlin 2.3.21 distribution (archive checksum verified).
No APK was produced or emulator run dispatched from this failed build.

Compiler-helper repair `05fe5d4cb77e39555b56667e5271a11c7317ff8d` is pushed.
Its intermediate build `50293341231` was cancelled to incorporate the separately
reviewed send-as reaction fix before the final APK and 20-device dispatch.

The two commits from [PR #23](https://github.com/s0nd3r-py/RustGram-Android/pull/23)
are integrated as `754ac8478` and `84d8225a3`. Recent-row cleanup now uses the
same selected sender identity as insertion, including forwarded thread routing.
Paid rows and other peer rows are preserved. Parent CI `50293309490` demonstrated
the candidate test failing against baseline `ab5bc063a` and passing against
`ca5edd933`; the combined source independently passes 35,035 extracted production
assertions. The integrated three files match the reviewed parent revision exactly,
and the tested compiler-helper repair is unchanged. The additional specialist
review could not execute because its service was unavailable; direct source review
and retained test/CI evidence support this integration, not a successful specialist run.

Pending acceptance: final fixed APK compilation, repeated device coverage,
real-account settings crash reproduction, visual and gesture review, usable
frame metrics, permission-return behavior, live remote activity and NFT gifts.
The settings crash and reported iOS bubble leak are not confirmed fixed.
