# goc-raft

> **Language**: [English](README.md) | 中文

[![CI](https://github.com/qizhanchan/goc-raft/actions/workflows/ci.yml/badge.svg)](https://github.com/qizhanchan/goc-raft/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

用 [goc](https://github.com/qizhanchan/goc) 写的 Raft 共识库。需要 goc 0.1.1 以上。

```bash
goc get github.com/qizhanchan/goc-raft
```

```go
import "github.com/qizhanchan/goc-raft" // 包名 raft
```

分两层：

- **`Core`**：etcd-raft 式的纯状态机。`Step(msg)` / `Tick()` / `Propose(...)` 输入，`Ready()` 输出“要持久化什么、发什么、应用什么”，
  不做 I/O、确定性（选举超时随机数由 `Seed` 决定），在模拟网络上单测。
- **`Raft`**：驱动层，hashicorp/raft 风格的 API：文件日志（分段 WAL）+ 元数据文件（term/vote）+ 文件快照库、TCP 传输、
  用户 FSM 在独立线程上应用，`Apply` / `Barrier` / `AddVoter` / `RemoveServer` / `Snapshot` / `Shutdown`。

## 功能

选举（PreVote、CheckQuorum/领导租约；`Core.SetClock` / `QuorumClock` 供驱动判断自己是否仍是唯一的领导者）、日志复制（probe/replicate 流控、每条消息最多 `MaxAppendEntries` 条、在途上限）、
冲突截断、单成员变更（一次只允许一个未提交的配置，hashicorp 式“追加即生效”）、非投票成员、移除领导者（提交后下台）、
领导权转移（追平后 TimeoutNow，超时放弃）、快照（本地触发 + 阈值自动 + 向落后/新成员发送 InstallSnapshot）、日志压缩
（保留 `TrailingLogs`）、重启恢复（快照 + WAL 重放，FSM 从快照恢复后重放提交的条目）。

## API 概要

```go
// 存储与引导
raft.BootstrapCluster(dir, &conf) error            // 新集群：配置写成第 1 条日志；已有状态 → ErrCantBootstrap
raft.HasExistingState(dir) (bool, error)

// 传输
tr, err := raft.NewTCPTransport("127.0.0.1:0", "")                   // 自己监听；"" 通告实际地址
tr := raft.NewStreamTransport(addr, "meta\n", conns)                 // 连接由多路复用器送来

// 启动
cfg := raft.DefaultConfig(); cfg.LocalID = "n1"
r, err := raft.NewRaft(&cfg, new(myFSM{...}), dir, move tr)          // r 是句柄，可复制、跨线程

resp, err := r.Apply(data, timeout)     // resp 是 FSM.Apply 返回的 error（FSM 的“回答”），err 是 raft 的错误
r.Barrier(timeout); r.Snapshot(timeout)
r.AddVoter(id, addr, timeout); r.AddNonvoter(...); r.DemoteVoter(id, t); r.RemoveServer(id, t)
r.LeadershipTransferToServer(id, timeout)
r.State(); r.Leader() (addr, id); r.CurrentTerm(); r.LastIndex(); r.CommitIndex(); r.AppliedIndex()
r.GetConfiguration() (Configuration, index, error); r.LastCommandIndex(upTo); r.Stats() map[string]string
r.Shutdown()                            // 幂等，可多线程同时调

// FSM（在 apply 线程上调用，一次一个）
type FSM interface { Sendable; *Apply(l *const Log) error; *Snapshot() (Box[FSMSnapshot], error); *Restore(r *io.Reader) error }
type FSMSnapshot interface { Sendable; *Persist(sink *SnapshotSink) error; *Release() }   // Persist 在单独线程上跑
```

错误值：`ErrNotLeader`、`ErrLeadershipLost`、`ErrRaftShutdown`、`ErrEnqueueTimeout`、`ErrLeadershipTransferInProgress`、
`ErrCantBootstrap`、`ErrNothingNewToSnapshot`、`ErrUnknownServer`、`ErrConfigurationChanging`、`ErrCorrupt`。
类型：`ServerID`、`ServerAddress`、`Server{Suffrage, ID, Address}`、`Voter`/`Nonvoter`、`Configuration{Servers}`（`Clone`、`IsVoter`、`Voters`）、
`Log{Index, Term, Type, Data}`、`LogCommand`/`LogNoop`/`LogBarrier`/`LogConfiguration`、`RaftState`。

## 线程与所有权

| 线程 | 拥有 | 说明 |
|---|---|---|
| raft 循环 | `Core`、WAL、快照库、待答复的提案、各 peer 发送队列 | 收件箱 `queue.Queue[event]`；每批事件后处理一次 `Ready`：先落盘（hard state、收到的快照、条目，fsync），再发消息，最后把已提交条目交给 apply 线程 |
| apply | 用户 FSM（`Box[FSM]`） | 按序 `Apply`；`Barrier`/配置变更在这里答复；快照时调 `FSM.Snapshot()` 再起一个线程跑 `Persist` |
| 快照持久化 | `FSMSnapshot` | 写完通知 raft 循环压缩日志 |
| 每个 peer 一个发送线程 | 出站 `net.Conn` | 队列满或发送失败即丢弃（raft 容忍丢包），并报告 unreachable / 快照失败 |
| accept + 每个入站连接一个读线程 | 入站 `net.Conn` | 读到的消息 `TrySend` 进收件箱（满了就丢），带读超时轮询停止标志 |

API 调用方经收件箱提交请求，用一次性的 `queue.Queue` 等答复；状态查询读一个 `sync.Mutex[status]` 快照（raft 循环每轮更新）。

## 磁盘格式

`dir/meta`（hard state，临时文件 + fsync + rename）、`dir/wal/<首条索引>.wal`（记录 `[u32 len][u32 crc32][kind|body]`；
每段以 base 记录开头，标出前一条的 index/term；索引不大于已有末尾的条目表示截断重写；末段尾部撕裂的记录在打开时截掉，
其它位置损坏报 `ErrCorrupt`）、`dir/snapshots/<index>-<term>.snap`（头 + 元数据 + 数据 + 长度/crc 尾，默认保留 2 个，
坏的最新快照跳过用上一个）。收到领导者快照：先存快照，再重置 WAL；重启时若 WAL 与最新快照不衔接（中途崩溃），丢弃 WAL 从快照之后重来。

## 传输协议

每个节点向每个 peer **单向**拨号只写；连接开头写 preamble（多路复用路由用，例如 `"meta\n"`），然后是帧 `[u32 BE 长度][载荷]`：
第一帧 hello（发送方 id、地址——接收方配置里还没有发送方时靠它回信），之后每帧一条 `Message`（varint 编码，见 `codec.goc`），
快照数据随 `MsgSnap` 一帧发出（上限 1 GiB）。

## 与 hashicorp/raft 的差异

- **不兼容 boltdb**；日志/稳定存储/快照库合在一个目录里，不可替换（没有 LogStore/StableStore/SnapshotStore 接口）。
- `FSM.Apply` 返回 `error` 作为响应而不是 `interface{}`；`Restore` 收 `*io.Reader`。
- 返回值不是 future：`Apply`、`AddVoter` 等直接阻塞到完成或超时；`timeout` 覆盖整个等待（hashicorp 只管入队）；超时返回
  `ErrEnqueueTimeout`，条目之后仍可能提交。
- `NotifyCh` 是 `queue.Queue[bool]`，用 `TrySend`：队列满时丢通知而不是卡住 raft（hashicorp 阻塞发送）。
- `AddVoter` 直接加为投票者（没有 Staging 阶段）；配置变更在库内排队，一次提交一个。`LeaderLeaseTimeout`、`CommitTimeout` 只为兼容保留，不起作用
  （租约就是选举超时）。
- 节拍：`HeartbeatTimeout/10` 一拍，心跳每拍一次，选举超时 `[ElectionTimeout, 2×ElectionTimeout)`。默认开启 PreVote 与 CheckQuorum。
- `GetConfiguration` 总是返回副本（hashicorp 返回内部切片）。
- 没有日志输出（hclog）、指标、`VerifyLeader`、`ReloadConfig`、`UserSnapshot` 打开快照读取。

## 已知限制

- 快照整块装进内存、整块随一帧发送；适合元数据组，不适合 GB 级状态机。
- 内存里保留 `TrailingLogs` 之后的全部日志（Core 持有日志）。
- 没有联合共识（joint consensus），只做单成员变更。
- 没有 TLS / 认证；传输只应跑在可信网络。
- 网络分区只在 `Core` 的模拟测试里覆盖；驱动层的端到端测试覆盖复制、故障切换与重新加入、成员变更、快照安装、重启恢复、领导权转移、并发关闭。

## 测试

`goc test .`：

- `core_test.goc` / `sim_test.goc`：确定性模拟网络（带“磁盘”的节点、分区、崩溃重启、快照），思路取自 etcd-raft 的 raft_test/paper_test
  与 hashicorp 的 raft_test：选举一主、复制与跟随者拒绝提案、大积压分批、故障切换丢弃未提交、少数派分区不能提交、PreVote 稳定任期、
  加/删成员（含删除领导者）、一次一个配置变更、非投票者、向落后者/新成员装快照、全体重启恢复、投票持久化、领导权转移与超时、
  20 个种子的随机故障（每步检查“同任期两主”“已提交前缀一致”“FSM 互为前缀”，最后收敛）。
- `storage_test.goc`：WAL 轮转/截断重放/压缩、撕裂尾、中段损坏、快照后重置、与快照对账、hard state、快照库保留与损坏回退、编解码往返与截断。
- `raft_test.goc`：127.0.0.1 临时端口上的真实集群（文件存储 + TCP），等待都是带宽松期限的轮询。

## 参与

欢迎提 issue 和 pull request。改动请带测试，并运行 `scripts/check.sh`。变更见 [CHANGELOG](CHANGELOG.zh.md)；安全漏洞请在仓库的 [Security 页](https://github.com/qizhanchan/goc-raft/security/advisories/new)私下报告，不要开公开 issue。

## 许可

MIT，见 [LICENSE](LICENSE)。
