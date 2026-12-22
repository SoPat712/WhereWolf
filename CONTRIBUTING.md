# Contributing to WhereWolf

Bug reports, ideas and pull requests are welcome.

## Bugs and ideas

Open an issue with the matching form. For a bug, include your iPhone and iOS version, the WhereWolf version from the
bottom of Settings, your server if it matters, and the steps that cause it. Issues are public: leave out your location
history, server address and credentials, and crop screenshots of the map. Security problems go through
[SECURITY.md](SECURITY.md) instead.

## Pull requests

1. Set up the project with [docs/development.md](docs/development.md).
2. Read the part of [docs/architecture.md](docs/architecture.md) you're changing. Many of its rules exist because the
   obvious alternative failed.
3. Keep to one change per pull request, and say what it does and how you checked it. For anything visible, add before
   and after screenshots in light and dark mode.
4. Run the tests your change touches, then the whole suite. Add a test for a bug you fix.
5. Add a line to [CHANGELOG.md](CHANGELOG.md) under Unreleased if someone using the app would notice the change.

A few things to keep in mind:

- Match the code around you. The core (`GLManager`, the queue, uploads) stays Objective-C; screens are SwiftUI.
- Never drop recorded points. They leave the queue only once the destination has accepted them.
- Recording, saving and sending must work without the app on screen.
- Controls need VoiceOver labels, 44-point targets, Dynamic Type and Reduce Motion support.
- New dependencies need a very good reason; there is one.
- Never commit personal data: real locations, server addresses, credentials, device IDs or signing teams. Tests use
  invented places and `example.com` or `.test` addresses.

By contributing, you agree to release your contribution under the project's
[Apache License 2.0](LICENSE).
