# Contributing

Thanks for helping improve Sleep Scheduler.

## Development setup

1. Open `SleepScheduler.xcodeproj` in Xcode 15+.
2. Set your signing team in the `SleepScheduler` target.
3. Run the app and validate behavior from the menu bar UI.

## Running tests

- In Xcode: Product -> Test
- CLI:

```bash
xcodebuild -project SleepScheduler.xcodeproj -scheme SleepScheduler -destination 'platform=macOS' test
```

## PR guidelines

- Keep changes focused and easy to review.
- Include a short test plan in the PR description.
- Update docs when behavior changes.
- Do not remove global `pmset` cleanup behavior unless discussed in an issue first.

## Reporting issues

When reporting a bug, include:

- macOS version
- Sleep Scheduler version/build
- Steps to reproduce
- `pmset -g sched` output
- Relevant lines from `~/Library/Logs/SleepScheduler/events.log`

