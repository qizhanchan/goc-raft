# 变更记录

> **Language**: [English](CHANGELOG.md) | 中文

版本号遵循[语义化版本](https://semver.org/lang/zh-CN/)。1.0 之前接口仍可能改变。

## [0.1.1] - 2026-12-26

### 新增

- `Core.SetClock` 和 `Core.QuorumClock`：领导者可以判断到什么时候为止自己一定是唯一的领导者。
- MIT 许可证。

### 修复

- 跟随者丢了整整一个窗口的追加消息、但仍应答心跳时，再也收不到任何消息。

## [0.1.0] - 2026-12-26

- 首个版本：`Core`，以及带文件存储和 TCP 传输的 `Raft`。

[0.1.1]: https://github.com/qizhanchan/goc-raft/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/qizhanchan/goc-raft/releases/tag/v0.1.0
