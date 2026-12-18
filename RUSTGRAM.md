# RustGram Android QA

Configured for 20 Android personas, up to 20 concurrent jobs, iOS/web disabled,
screen recordings enabled, and `briefs/rustgram.md`. Source/APK defaults are pinned
to RustGram build-269, commit cd5611499b2fd48422970f3ab0f6f386dfb2bf34.
This tests the published APK, not uncommitted local changes.

For the actual 20-emulator baseline, failure classification and current limits,
see [the December 18 evidence report](docs/rustgram-qa-2026-12-18.md).
The separate `rustgram-device-qa.yml` workflow runs deterministic offline probes;
it does not use the model-driven template described below.

## One-time owner setup

Run `bash setup.sh` here in your own terminal. Enter the model credential only
at its hidden prompt. The script creates the private decryption key locally,
sets GitHub secrets and pushes your public key. Do not paste secrets into chat.

## Before launching the full run

The release APK contains ARM native libraries; the template uses x86_64 Google
APIs emulators. Validate installation and cold launch before treating a run as
application coverage. Translation support can vary by API image. If incompatible,
supply an x86_64 QA APK with all native dependencies or a suitable ARM runner.

Start with one persona:

```bash
gh workflow run agent-testers.yml -f android_personas=rg01-login
```

A successful smoke run on one API image does not validate every other image.
For authenticated coverage provision isolated QA accounts and fixtures first.
The current harness does not automatically sign in Telegram accounts. Without
that, most areas must be marked BLOCKED. Never upload personal Telegram sessions.

After prerequisites are met, the configured full run is:

```bash
gh workflow run agent-testers.yml
```

Model usage consumes API balance or subscription limits. Actual concurrency
also depends on GitHub account quotas. Public job logs are public; screenshots,
reports and videos are encrypted. No production messages, calls or invitations.

## Observe

https://github.com/s0nd3r-py/RustGram-mobile-testers/actions

During a run: job statuses and logs (`gh run watch RUN_ID`). This template does
not provide live video streams of the phones. After jobs finish, run locally:

```bash
bash scripts/collect.sh RUN_ID
python3 scripts/dashboard.py runs/RUN_ID
```

Open the full localhost URL with token printed by the dashboard. Results are
in `runs/RUN_ID/SUMMARY.md`; per-persona folders contain recordings and evidence.
The map shows reached screens, not proof of complete app coverage.

The direct OpenAI-compatible runner and deterministic device workflow capture
continuous logcat separately from screenshots. Device loss can still truncate
logs and recordings; inspect per-lane outcomes before claiming coverage.
