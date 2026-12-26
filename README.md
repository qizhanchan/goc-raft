# goc-raft

> **Language**: English | [中文](README.zh.md)

[![CI](https://github.com/qizhanchan/goc-raft/actions/workflows/ci.yml/badge.svg)](https://github.com/qizhanchan/goc-raft/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

The Raft consensus algorithm as a library for [goc](https://github.com/qizhanchan/goc), written in goc alone. Needs goc 0.1.1 or later.

```bash
goc get github.com/qizhanchan/goc-raft
```

```go
import "github.com/qizhanchan/goc-raft" // package raft
```

It has two layers:

- **`Core`** is a pure state machine in the manner of etcd-raft. `Step(msg)`, `Tick()` and `Propose(...)` go in; `Ready()` says what to persist, send and apply. It does no I/O and is deterministic (`Seed` decides the random election timeouts), and is tested on a simulated network.
- **`Raft`** drives it, with an API in the manner of hashicorp/raft: a log in files (segmented WAL), a file for term and vote, snapshots in files, a TCP transport, and your FSM on a thread of its own. `Apply`, `Barrier`, `AddVoter`, `RemoveServer`, `Snapshot`, `Shutdown`.

## Features

- Elections with PreVote and CheckQuorum (leader leases). `Core.SetClock` and `QuorumClock` let a driver tell whether it is certain to be the only leader.
- Replication with flow control by probing and streaming, up to `MaxAppendEntries` entries per message and a limit of messages in flight; conflicting entries are cut off.
- Membership changes of one server at a time; a configuration takes effect when it is appended, and only one may be uncommitted, as in hashicorp/raft. Non-voters. A leader that is removed steps down once that is committed.
- Leadership transfer: `TimeoutNow` once the target has caught up, given up after a while.
- Snapshots on demand and by threshold, sent to servers that are new or too far behind. The log is compacted down to `TrailingLogs`.
- Recovery from the snapshot and the log.

## API

```go
// Storage and founding
raft.BootstrapCluster(dir, &conf) error            // a new cluster: conf becomes the first entry; ErrCantBootstrap if there is state
raft.HasExistingState(dir) (bool, error)

// Transport
tr, err := raft.NewTCPTransport("127.0.0.1:0", "")                   // listens itself; "" advertises the actual address
tr := raft.NewStreamTransport(addr, "meta\n", conns)                 // connections come from a multiplexer

// Running
cfg := raft.DefaultConfig(); cfg.LocalID = "n1"
r, err := raft.NewRaft(&cfg, new(myFSM{...}), dir, move tr)          // r is a handle: copy it, use it from any thread

resp, err := r.Apply(data, timeout)     // resp is what FSM.Apply returned (the FSM's answer), err is raft's error
r.Barrier(timeout); r.Snapshot(timeout)
r.AddVoter(id, addr, timeout); r.AddNonvoter(...); r.DemoteVoter(id, t); r.RemoveServer(id, t)
r.LeadershipTransferToServer(id, timeout)
r.State(); r.Leader() (addr, id); r.CurrentTerm(); r.LastIndex(); r.CommitIndex(); r.AppliedIndex()
r.GetConfiguration() (Configuration, index, error); r.LastCommandIndex(upTo); r.Stats() map[string]string
r.Shutdown()                            // may be called again, and by several threads at once

// The FSM: called on the apply thread, one call at a time
type FSM interface { Sendable; *Apply(l *const Log) error; *Snapshot() (Box[FSMSnapshot], error); *Restore(r *io.Reader) error }
type FSMSnapshot interface { Sendable; *Persist(sink *SnapshotSink) error; *Release() }   // Persist runs on a thread of its own
```

Errors: `ErrNotLeader`, `ErrLeadershipLost`, `ErrRaftShutdown`, `ErrEnqueueTimeout`, `ErrLeadershipTransferInProgress`, `ErrCantBootstrap`, `ErrNothingNewToSnapshot`, `ErrUnknownServer`, `ErrConfigurationChanging`, `ErrCorrupt`.

Types: `ServerID`, `ServerAddress`, `Server{Suffrage, ID, Address}`, `Voter`/`Nonvoter`, `Configuration{Servers}` (`Clone`, `IsVoter`, `Voters`), `Log{Index, Term, Type, Data}`, `LogCommand`/`LogNoop`/`LogBarrier`/`LogConfiguration`, `RaftState`.

## Threads and ownership

| Thread | Owns | |
|---|---|---|
| Raft loop | `Core`, WAL, snapshot store, proposals waiting for an answer, the peers' send queues | Its inbox is a `queue.Queue[event]`. After each batch it handles one `Ready`: persist (hard state, received snapshot, entries, fsync), then send, then hand committed entries to the apply thread |
| Apply | Your FSM (`Box[FSM]`) | `Apply` in order; answers `Barrier` and configuration changes; calls `FSM.Snapshot()` and starts a thread for `Persist` |
| Snapshot | `FSMSnapshot` | Tells the raft loop when it is done, which then compacts the log |
| One sender per peer | The outgoing `net.Conn` | Drops messages when the queue is full or sending fails, which raft tolerates, and reports the peer unreachable or the snapshot failed |
| Accept, and one reader per incoming connection | The incoming `net.Conn` | Puts messages into the inbox with `TrySend`, dropping them when it is full; polls the stop flag between read timeouts |

Callers put requests into the inbox and wait on a `queue.Queue` used once. Status is read from a `sync.Mutex[status]` that the raft loop updates every round.

## Files

- `dir/meta`: the hard state, replaced by writing a temporary file, fsync and rename.
- `dir/wal/<first index>.wal`: records `[u32 len][u32 crc32][kind|body]`. Each segment starts with a base record naming the index and term before it. An entry whose index is not above the last one cuts the log there and replaces what follows. A record torn at the end of the last segment is cut off when opening; damage anywhere else is `ErrCorrupt`.
- `dir/snapshots/<index>-<term>.snap`: header, metadata, data, and a trailer with length and CRC. Two are kept; if the newest is damaged, the one before is used.

A snapshot from the leader is stored before the WAL is reset. If the WAL does not follow on from the newest snapshot after a restart (a crash in between), it is dropped.

## Protocol

Each node dials each peer and only writes on that connection. A connection starts with a preamble by which a multiplexer can route it (for example `"meta\n"`), followed by frames `[u32 BE length][payload]`. The first frame is a hello with the sender's id and address, needed to answer a sender not yet in the receiver's configuration. Each later frame is one `Message` in varint encoding (`codec.goc`). A snapshot's data is in the frame of its `MsgSnap`, up to 1 GiB.

## Differences from hashicorp/raft

- **Not compatible with its boltdb files.** Log, stable store and snapshots are in one directory and cannot be replaced: there are no `LogStore`, `StableStore` and `SnapshotStore` interfaces.
- `FSM.Apply` answers with an `error` instead of an `interface{}`; `Restore` takes an `*io.Reader`.
- No futures: `Apply`, `AddVoter` and the others block until done or timed out, and `timeout` covers all of the wait, not just enqueueing. After `ErrEnqueueTimeout` the entry may still be committed.
- `NotifyCh` is a `queue.Queue[bool]` fed by `TrySend`: when it is full, notifications are lost and raft is not held up.
- `AddVoter` adds a voter right away, without a staging phase. Configuration changes queue up and are committed one by one. `LeaderLeaseTimeout` and `CommitTimeout` exist for compatibility and do nothing; the lease is the election timeout.
- A tick is `HeartbeatTimeout/10`, with a heartbeat on each. The election timeout is in `[ElectionTimeout, 2×ElectionTimeout)`. PreVote and CheckQuorum are on by default.
- `GetConfiguration` always returns a copy.
- No log output, no metrics, no `VerifyLeader` or `ReloadConfig`, and no opening of a `UserSnapshot` to read it.

## Known limitations

- A snapshot is in memory as a whole and sent in one frame: fine for metadata, not for state of gigabytes. A driver of your own on `Core` can do better, as [goc-queue](https://github.com/qizhanchan/goc-queue) does.
- All of the log after `TrailingLogs` is in memory.
- No joint consensus, only changes of one server.
- No TLS and no authentication: use the transport on a trusted network only.
- Network partitions are tested on `Core` in simulation. The tests of `Raft` over TCP cover replication, failover and return, membership, snapshots, recovery, leadership transfer and concurrent shutdown.

## Tests

```bash
scripts/check.sh     # formatting, vet and all tests
```

- `core_test.goc`, `sim_test.goc`: a deterministic simulated network of nodes with "disks", with ideas from the tests of etcd-raft and hashicorp/raft. They cover elections, replication, backlogs, failover, partitions, membership, snapshots, restarts, leadership transfer and leases, and 20 seeds of random faults with safety checked at every step.
- `storage_test.goc`: rotation, truncation and compaction of the WAL, torn and damaged records, snapshots and hard state, encoding.
- `raft_test.goc`: real clusters on 127.0.0.1 with files and TCP.

## Contributing

Issues and pull requests are welcome, in English or Chinese. Please bring a test and run `scripts/check.sh`. Changes are in the [changelog](CHANGELOG.md). Report vulnerabilities in private on the [Security tab](https://github.com/qizhanchan/goc-raft/security/advisories/new), not in a public issue.

## License

MIT, see [LICENSE](LICENSE).
