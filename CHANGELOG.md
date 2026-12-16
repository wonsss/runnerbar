# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- New interface: a menu bar panel with running jobs and problems, one window
  for runners, this Mac and the recovery log, and one settings window. It
  replaces the nested menu and the card dashboard.
- Add runner form that lists your repositories and needs nothing else.
- Recent jobs show their result and how long they took.
- **Remove completely**: stops a runner, deletes its GitHub registration and
  login service, and moves its folder to the Trash in one step. Lowering the
  runner count does the same for the extra replicas. An entry
  that only repeats another one's folder is taken off the list and nothing else.
- Per-runner **Auto-recover** switch (`autoRecover`).
- Runners set up in `~/actions-runners` but missing from the config are offered
  for adding. Entries whose runner is no longer on this Mac or on GitHub say so.
- The app honours `RUNNERBAR_CONFIG` and picks up config edits while running.
- Unit tests, also run in CI.

### Fixed

- Current jobs and queue hangs never showed up, because the GitHub request was
  sent as a POST.
- The watchdog restarted healthy runners, and killed their jobs, when GitHub
  could not be reached. It also revived runners the user had stopped and
  repeated the same failure alert on every refresh.
- Clean Up could delete files of a `gui` runner in the middle of a job.
- A typo in the config file opened an empty config, and the next save erased
  the runner list. In-app saves also overwrote edits made by scripts.
- Lowering the runner count reported success even when GitHub kept the
  registration.
- Stopping or restarting a `gui` runner left its listener running.
- Scaling up a `gui` runner installed the new replicas as services.
- RunnerBar froze when a command printed more than 64 KB.
- CI looked for warnings in a cached build, so it never found any.
- Free disk space was measured against the system volume only, so a nearly full
  disk looked almost empty and the warning never appeared.
- `swift run RunnerBar` crashed at launch.
- Recent events were empty for `gui` runners and showed UTC times.

### Changed

- `gui` runners keep running when RunnerBar quits.
- Stop, restart, and scale-down ask first when a job is running.

- Prepared the repository for open-source release: neutralized personal
  paths and service-specific defaults, set bundle ID to
  `io.github.wonsss.runnerbar`, and use the system time zone for dashboard
  timestamps.

## [0.1.0] - 2026-10-11

Initial public release.

### Added

- Menu bar dashboard for repo-scoped GitHub self-hosted runners: online/busy
  status, queued and in-progress runs, and per-runner service control
  (start/stop/restart, individually or all at once).
- `service` mode (GitHub `svc.sh` LaunchAgent) and `gui` mode (runner spawned
  as a RunnerBar child in the login session, for jobs that drive the iOS
  Simulator).
- Runner registration from the app ("Register New GitHub Runner...") and
  headless scripts: `runnerbar add` (interactive) and
  `runnerbar register` / `scripts/register-repo-runner.sh` (non-interactive).
- Replicas: scale one repo entry to N parallel runner instances sharing
  labels, each with its own directory and LaunchAgent.
- Watchdog: detects offline runners and queued-job hangs, auto-restarts with
  exponential backoff, notifies via macOS notification and optional Slack
  webhook only when recovery fails.
- Machine Health card: disk-free gauge with warning threshold, colima/Docker
  status, and a cleanup sheet (`_work` dirs, `docker system prune`,
  `supabase stop`, unavailable simulators).
- AC power policy controls (apply runner-friendly policy / restore defaults)
  via a macOS administrator prompt.
- AI provider health checks with selectable provider and fallback order
  (`codex`, `claude`), plus `scripts/run-ai-analysis.sh` for CI-side analysis
  with rate-limit fallback.
- English/Korean UI localization.
- Login agent install/uninstall scripts for starting RunnerBar at login.
