# RustGram Android: exploratory QA, UI and crash evidence

Use the tool commands, screenshot-after-EVERY-action rule, persona selection,
results/<persona>/ write scope and BOTH final report files from AGENT_BRIEF.md.
This brief replaces the generic Todo-app goals. Test only the installed RustGram
APK (application ID me.s0nd3r.rustgram); do not use the demo app.

## Truth and access

Find reproducible defects; do not claim all bugs or all screens were covered.
Record the APK version, Android version, device, locale, text scale and theme.
Use only an explicitly provisioned QA account on the Telegram TEST environment.
Do not enter a real phone number, request production login codes, inspect private
conversations, contact anyone, publish, purchase, delete an account or alter 2FA.
Use a disposable QA conversation or Saved Messages for permitted send tests.
Do not import a real Telegram session into the emulator. If the account is not
provisioned, explore onboarding, country selection, input validation, language,
permission denial and Back navigation; mark every authenticated area BLOCKED.
An authentication/setup/network limitation is not automatically an app defect.

## Exploration

Spend up to 100 meaningful actions on your persona's assigned area, then report.
After four distinct failed attempts at a barrier, record it and explore another
reachable path. Screenshot after every action and inspect it before continuing.
Scroll each assigned list to the bottom and back, including nested settings.
Record each reached screen by title AND navigation path; titles alone can repeat.
For each assigned feature exercise the entry, nested pages, sheets, validation,
empty/error state, Back, keyboard and return from the background when possible.
Mark each assigned screen PASS, FAIL, BLOCKED or NOT REACHED, with evidence.

Check truncation and wrapping, touch targets, keyboard/system-bar overlap,
contrast, light/dark appearance, maximum text scale, RTL and missing translations.
Judge RustGram by its intentional Telegram iOS visual language. Liquid glass,
blur and user customization are intentional, not defects by themselves.
Before calling a setting ineffective, leave and reopen its affected screen.
Preserve the initial settings; restore any reversible change after observing it.

## Assigned areas (goal in personas.json selects the primary lane)

1. Onboarding, login validation, country selector and language.
2. Main navigation, drawer, dialogs, unread counters and search.
3. Chat keyboard, text composition, edit/reply/selection and emoji.
4. Attachments, picker, camera permissions and cancellation.
5. Image/video viewer, rotate, navigation and lifecycle.
6. Download/upload progress, cancellation, retry and network error recovery.
7. Emoji, custom emoji, stickers, reactions and animated content.
8. Profiles, avatars, bio, shared media and profile settings.
9. Groups/channels/topics, members, permissions and search (QA fixtures only).
10. Contacts, search, invite/call screens (never initiate a real call or invite).
11. Standard settings: account, language, notifications, privacy and security.
12. Rust Control Center, General, Experimental and all nested pages.
13. Appearance, theme picker, app icons, banners, text and glass/blur settings.
14. Chats, messages/profiles, message menu, filters, folders and main tabs.
15. Notification settings, in-app overlay and return to the target QA chat.
16. Bot Studio, bot list/detail/editor and plugin UI; never execute untrusted code.
17. Rust Engine, Diagnostics, network/proxy screens and safe error presentation.
18. Storage, data/cache settings and background/foreground persistence; no clears.
19. Accessibility and RTL survey across all reachable settings, sheets and dialogs.
20. Lifecycle/stability: scroll, rapid Back/re-entry, rotate, background and relaunch.

Some areas require preloaded media, multiple QA accounts, bots or server features.
Record missing prerequisites explicitly. A missing fixture is not a passing test.

## Crash/ANR investigation

When permitted by the runner's tool policy, collect read-only runtime evidence
under results/<persona>/ (never print logs or sensitive text to public CI logs):

- Before testing: `adb logcat -b all -d -v threadtime > results/<persona>/logcat-before.txt`.
- After a suspected failure: save logs BEFORE running screen.py, then capture
  the required screenshot. screen.py clears logcat after each capture and prints
  only a short tail; a later logcat dump can miss the original exception. Save
  `adb logcat -b all -d -v threadtime > results/<persona>/logcat-after.txt`,
  `adb shell dumpsys activity exit-info me.s0nd3r.rustgram > results/<persona>/exit-info.txt`,
  and `adb shell pidof me.s0nd3r.rustgram > results/<persona>/pid.txt`.
- These are requests, not permission to bypass the runner's command allowlist.
  If a command is denied, report the missing evidence and continue with allowed
  screenshots. Do not change security policy or claim a collected stack trace.

Differentiate Java/Kotlin fatal exceptions, native signals/tombstones, ANRs,
process death, rendering stalls, intentional activity closure and emulator faults.
For native failures request the tombstone/backtrace from the harness if available.
Reopen the app once and repeat the minimal path once if safe. Keep both outcomes;
stop provoking that failure after two crashes. Do not clear data or reinstall.
For lag, state the observed interaction and approximate delay. Do not invent FPS,
memory, CPU, power or frame timings without a corresponding measurement artifact.

## Deliverables

Write report.md and findings.json exactly as required by AGENT_BRIEF.md; keep the
findings schema compatible. Add coverage.md listing reached paths and their
PASS/FAIL/BLOCKED/NOT REACHED status. Report the number of explored screens,
blocked paths, actions and reproduced failures. Each bug needs build/device,
preconditions, minimal steps, expected/actual behavior, severity, screenshots and
log filenames if available. Label single observations as unconfirmed.
Separate observed bugs from usability suggestions and setup limitations.
Never report NOT REACHED as PASS. Never claim the entire app is bug-free.
