# AgentStateCore

Agent identity, the durable per-agent journal and the data-folder layout for Corc's automation
(core-three plan §3.2, §3.7, session S0). SessionRotation, SessionMessaging, AgentBridgeCore and
AgentSignalsCore build on it. Pure logic plus file I/O. It depends on SessionAllocation only, so the
bridge helper and the App can both use it without depending on each other.

```
swift test          # the suite, including a real second process (journal-probe)
```

## What is here

| Area | Types |
|---|---|
| Identity | `AgentID`, `Generation`, `AgentRef`, `ConversationID`, `AgentProcessIdentity`, `AgentProcessDirectory` |
| Journal | `EventJournal`, `InMemoryEventJournal`, `FileEventJournal`, `JournalStream`, `JournalError` |
| Files | `WriterLock`, `AgentDataLayout`, `ProjectKey`, `BridgeSocketClaim`, `ReplyCaptureStore` (`agents/<id>/replies/`: a `Stop`'s whole reply, kept by the hook helper and taken once by the app) |
| Lineage | `LineageEvent`, `AgentLineage`, `LineageStore`, `LineageLoad` |

## Rules for callers

- **Never call the journals on the main actor.** The `async` journal functions do their file work
  (`pwrite`, then `F_FULLFSYNC`) under one lock on the calling thread. A flush can take tens of
  milliseconds.
- **Open journals through the layout.** Use `AgentDataLayout.openAgentJournal(_:)` and
  `openMessageJournal(_:)`, not `FileEventJournal.open(folder:lockFile:)`. They pair each folder with
  its own lock file. Two lock files for one folder make two writers.
- **One journal per agent per process.** A second open in the same process is read-only. A read-only
  journal never becomes the writer; open it again.
- **Writers can stop for good.** A writer turns read-only with `.lockLost` when its lock file is
  removed or replaced. It does the same with `.changedOutside` when its file is changed by anything
  else. Treat both as "automation off for this agent" until the app opens the journal again.
- **Check the data folder against projects.** I1a calls `AgentDataLayout.checkOutside(projectRoots:)`
  at launch and whenever a project is added.
- **Helpers never guess paths (I27).** `AgentDataLayout` has no default root and never reads HOME.
  The App injects `CommandOSDataFolder.url` or the Debug override. Every helper gets the data root and
  the socket path as arguments.
- **Check the override path as typed.** `URL(fileURLWithPath:)` turns a relative path into a full
  one. So the parser for `--commandos-data-folder` (I1a) must check the raw string before it builds
  the URL.
- **Close the bridge listener before `BridgeSocketClaim.release()`.**
- **Use one command id per write.** A replay must carry the same events. `LineageStore` compares the
  changes and ignores their times. Other events under a used id throw `JournalError.commandReused`.

## Known limits

- **Folder flushes are best effort.** A folder fsync error is ignored, and the folders above are not
  flushed. On APFS, `F_FULLFSYNC` on the file likely covers this.
- **Some last lines fail closed.** Power loss can leave a last line as zero bytes with a newline.
  An outside edit can strip a valid last line's newline. Either way the stream is refused (or the
  writer stops), and there is no repair path yet. A later action could set an unacknowledged last
  line aside.
- **The writer's memory grows.** The writer keeps every payload of a stream in memory. The message
  ledger has no compaction yet.
