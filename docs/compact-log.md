# Compact Log pilot

Build the Bastion scheme in Debug with Swift 6.3. Add the environment
variable `BASTION_RENDER_LOG=direct` to the Run action and launch when it is
safe to replace the running Bastion process. Open Activity → Log. The
Compact checkbox beside Follow switches back to the standard list.
Use `BASTION_RENDER_LOG=1` to compare with the SwiftUI-driven compact
adapter. Unset the variable to remove the experiment from the UI.

The table displays a single line per event. Select a row for the full native
detail view. Search and VoiceOver use the standard list. Copy and export
retain their original behavior. The vendored RenderKit base revision and local
changes are listed in `apps/apple/Packages/swift-render-kit/REVISION`.

With Follow off, scroll into the middle of a full feed and append events.
The same UUID should stay at the same offset until evicted. With Follow on,
a new matching event should reveal the tail. Selecting an older event or
receiving its result should leave the scroll position alone.

Run these checks from the repository root.

```sh
bash scripts/bench-log.sh local --check-direct
swiftc apps/apple/Bastion/LogAnchor.swift scripts/log-anchor-check.swift -o /tmp/bastion-anchor-check
/tmp/bastion-anchor-check
swift test --package-path apps/apple/Packages/swift-render-kit --filter RenderKitTableTests
```

This experiment uses the fixed-height Metal table. When the row count stays
constant, the adapter shifts cached cells and checks UUID and failure
status before reuse. Selection resolves by UUID. A count, locale or time
zone change forces a full reload. Direct mode observes the ring in the table coordinator
and reports changes in empty state to the pane. A separate detail view
observes the selected entry. The profile now reports shift CPU separately from reload.

## Full-ring burst comparison

Run `bash scripts/bench-log.sh eva` from the repository root on an idle Mac
with a visible desktop. The runner reserves the shared lock and stages a
standalone release executable using the actual LogPane, FeedRow, LogStore and
compact view. Audit export is stubbed. Only synthetic events are used.
The runner labels warm-ups WARMUP and publishes eight interleaved BURST
samples after MEASURED only when all runs pass. Require a successful exit
and all eight samples before comparing modes. Each compact batch must see
the submission counter advance before the next batch or final drain.
A missed interval invalidates the run even if a later redraw catches up.
Check host load and visibility before attributing a miss to the renderer.

Eva, 2026-12-20, 980 × 680 pt window, Follow enabled. Each process starts
with 2,000 entries. Each of 120 batches adds eight calls and attaches one
delayed result with alternating failure status. No payloads. Median across
four runs per mode, including a 500 ms drain in CPU and elapsed time.

| Metric                                        |   List | Compact |
| --------------------------------------------- | -----: | ------: |
| Process CPU per burst (ms)                    |   4049 |  1970.5 |
| Peak process RSS (MiB)                        |    117 |      98 |
| Elapsed (s)                                   |  5.679 |   5.488 |
| Store mutation p95 (ms)                       |  0.167 |   0.865 |
| Batch interval p95 including 33 ms sleep (ms) | 43.324 |  43.989 |

Each compact run recorded one startup fallback and 120 submissions with
zero timed fallbacks. Submissions do not measure displayed frames. The List
emitted an NSTableView reentrancy warning. Its animated Follow and richer
rows differ from the compact view. These numbers compare the complete
feed implementations, and neither timing measures input-to-display latency.

### Isolating mutation cost

Run `bash scripts/bench-log.sh eva --store` to repeat the same mutations
without a window. Each trial runs 120 batches. Shared trials retain the
previous array through each mutation. Paced trials sleep 33 ms before
each batch, outside the timer. Trials repeat in reverse order.

On Eva M2, paced p95 was 0.62–0.63 ms without a snapshot and 0.82–0.90 ms
with one. Back-to-back p95 was 0.08–0.12 ms without a snapshot and 0.12
and 0.73 ms with one. The latter varied substantially with trial order.
A slow batch can occur without a renderer. Compare store changes under
the same pacing and snapshot conditions before attributing a difference
to the table. These trials do not identify CPU frequency or core placement.

### Layout reuse experiment

After the ring and newest-first reply lookup, Eva M2 measured 1,947.5 ms
median compact process CPU per burst. Reusing up to 512 short Core Text
layouts across reloads by exact UTF-8 bytes and width measured 1,955 ms.
Adding column identity to avoid sharing Metal geometry across x positions
measured 1,969.5 ms. Each configuration had four compact samples with
120 submissions apiece and zero timed fallbacks. These were separate runs.

Removed the cache because it added state without a measured CPU gain.
This workload uses short tool names. Profile long messages that require
truncation separately before drawing conclusions about their layout cost.

### Profiling a compact burst

Run `bash scripts/bench-log.sh eva --profile` for one warm-up and three
compact runs. The staging script instruments temporary sources only and
fails if an insertion point disappears or becomes ambiguous. The standard
burst visibility, submission and fallback checks still apply.

- `CPU main` reports exclusive main-thread CPU milliseconds per burst.
  Snapshot covers the filtered entries read, adapter covers updateNSView
  outside nested scopes, layout covers label construction, and draw
  includes Metal submission. Other includes framework work and the driver.
  Process CPU also counts other threads. Neither measures WindowServer.
- `TIME` reports valid count, lower median and p95 in milliseconds.
  Acquisition, geometry, encoding and scheduling are wall times. GPU time
  comes from command buffer timestamps. Present starts before acquisition
  and ends at drawable presentation. It overlaps those stages and excludes
  earlier model and view work. Check dropped and pending counts separately.
- The CPU interval includes the 500 ms drain. Frame diagnostics can wait
  another 200 ms outside that interval for asynchronous callbacks.

Eva M2, three runs of 120 batches each, all 360 presentation times valid.
Median process CPU was 1,947 ms. Main-thread medians included 478 ms for
label construction, 184 ms for reload, 151 ms for the adapter, 128 ms
for draw, 94 ms for refresh, 29 ms for snapshots and 25 ms for mutation.
759 ms remained outside those scopes. A separate stack sample showed
SwiftUI graph updates enclosing adapter and layout work, so inclusive
SwiftUI samples overlap these timers. Median per-run p95 was 0.20 ms
on the GPU and 34.77 ms from drawable acquisition start to presentation.

### Persistent host experiment

Run `bash scripts/bench-log.sh eva --host` for one warm-up per mode and
three rotated measurements per mode. Each process gets its own window.
The staging script patches disposable sources. All three modes keep the
same AppKit table instance during a burst.

- Baseline uses the compact adapter and a full reload.
- Incremental keeps the header and moves cached cells when the ring
  evicts rows. Reuse requires matching UUID and failure status.
- Direct adds a one-shot observation of the ring, rearmed on the main
  actor after each batch. The table still builds an array snapshot.
  This changes scheduling and avoids invalidating the SwiftUI parent.

The harness checks the attached table, cached tail message, delayed
reply status and a surviving status cell after each submitted batch.
These checks do not measure display latency. The benchmark exercises the app coordinator with
a full ring, Follow on, fixed columns, no filtering and no interaction.
The windowless direct check exercises filtering, selection, delayed replies,
empty state and teardown. Check interactive scrolling, appearance and
VoiceOver manually before considering default use.

The original staged prototype on Eva M2 measured process CPU per burst in ms (three runs per mode).
Baseline 1953, 1864, 1976. Incremental 1531, 1575, 1682. Direct 1058,
1022, 810. Median elapsed times were 5.406, 5.433 and 5.499 seconds.
All nine runs submitted 120 frames with zero timed fallbacks. Direct
recorded two startup fallbacks versus one for each other mode.

### Native table control

Run `bash scripts/bench-log.sh eva --native` for direct RenderKit versus
a view-based NSTableView. Both use the direct observer, snapshot, formatting
and fixed Follow workload above. The native table reuses text fields,
copies unchanged strings from surviving prepared rows and formats changed
or new cells. Each process runs one burst. One warm-up per mode precedes
eight interleaved measured runs.

On Eva M2, RenderKit used 1069, 914, 1061 and 1042 ms of process CPU
versus 1559, 1608, 1603 and 1629 ms for NSTableView. Median peak RSS
was 99 versus 95 MiB. All batches passed the content checks. RenderKit
recorded two startup fallbacks per run and none during measurement.

The updates field counts successful Metal submissions or distinct tail
messages drawn by the native text field. Each reached 120 in every run.
Neither establishes presentation latency. Process CPU excludes GPU and
WindowServer work. This compares two complete adapters for short messages,
with no interactive scrolling or editing.
