# Changelog

> **Language**: English | [中文](CHANGELOG.zh.md)

Versions follow [Semantic Versioning](https://semver.org/). Before 1.0 the API may still change.

## [0.1.1] - 2026-12-26

### Added

- `Core.SetClock` and `Core.QuorumClock`: until when a leader is certain to be the only one.
- MIT license.

### Fixed

- A follower that had lost a whole window of appends, but still answered heartbeats, was never sent anything more.

## [0.1.0] - 2026-12-26

- First release: `Core`, and `Raft` with file storage and a TCP transport.

[0.1.1]: https://github.com/qizhanchan/goc-raft/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/qizhanchan/goc-raft/releases/tag/v0.1.0
