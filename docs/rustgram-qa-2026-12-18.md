# RustGram device QA — 2026-12-18

Status: baseline collected; [draft fix PR #22](https://github.com/s0nd3r-py/RustGram-Android/pull/22)
is available. Fixes await a matching APK and device rerun.

[Baseline run 50278373589](https://github.com/s0nd3r-py/RustGram-mobile-testers/actions/runs/50278373589)
launched 20 separate API 34 Google APIs x86_64 emulators, using ARM64 translation.
These were deterministic instrumentation scenarios, not successful model-driven testers.
OmniAI requests from the hosted runners returned HTTP 403, `region_unavailable`.

The APK was published build-269, re-signed with a disposable instrumentation key.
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
arm32 job fetched that dependency successfully; the failed jobs were retried.

Second batch `6fb2c72e7065c420d60da8570405d9748008f477` adds cache-before-notify
activity refresh, scoped delayed detection, permission-return refresh, profile
mask/avatar/gift corrections and coordinated Material sheet dismissal.
Focused host checks passed, including 20,685 banner composition assertions and
compiled choice-sheet lifecycle replay. These do not prove Android rendering.
[Matching build 50283136958](https://github.com/s0nd3r-py/RustGram-Android/actions/runs/50283136958)
is in progress.

[Baseline rerun 50283136828](https://github.com/s0nd3r-py/RustGram-mobile-testers/actions/runs/50283136828)
used the second batch's repaired probe with published build-269. All 20 jobs
failed; observed instrumentation output reports `ClassNotFoundException` for
`org.telegram.ui.ActionBar.BaseFragment` before screen coverage. APK/probe
compatibility is under investigation; this is not evidence of 20 app crashes.
The workflow
records the exact source SHA. Updated isolation preserves only root adbd TCP
replies while rejecting other outbound traffic; fixture repairs address R8
constants, current-user prerequisites and preview resources. The rerun validates
the harness repairs, not the app fixes. A later run must specify `app_run` from
the successful matching app build.

Visual inspection of 15 baseline screenshots confirmed iOS settings rows
crossing the fixed title/back-button area while scrolling (lane 11, pass 6,
scroll 1 and 3); a narrow repair is under investigation. Material choice stills
showed rounded bottom selection clipping, but cannot establish transient pressed
states or animation quality.

Pending acceptance: matching fixed APK compilation, repeated device coverage,
real-account settings crash reproduction, visual and gesture review, usable
frame metrics, permission-return behavior, live remote activity and NFT gifts.
The settings crash and reported iOS bubble leak are not confirmed fixed.
