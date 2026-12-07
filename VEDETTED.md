# Vedette 1.2.0 — the `vedetted` engine daemon

Branch `feat/vedetted`, based on `main` @ `7412ef98` (1.1.15-1). Follows the
1.1.15 code review (root causes 1–7). Status: CI-built, **not yet run on a
device**.

## Why

Up to 1.1.15 the whole policy engine ran inside `runningboardd`. That made it
fragile (a `runningboardd` restart or a failed injection silently dropped all
state, and nothing noticed), and the engine was purely event-driven: rules were
applied once at launch or on a settings change and never checked again.

## Architecture

```
 injected processes ──notify "com.udevs.vedette.notify-pid" (state = pid)──┐
                                                                            │
 runningboardd + Vedette.dylib (forwarder only)                             ▼
   -[RBProcess _applyState:] hook ──"com.doimty.vedette.process-state"──▶ vedetted (root launch daemon)
   on load ──────────────────────────"com.doimty.vedette.forwarder-ready"─▶   VDTEngine.mm: prefs snapshot,
                                                                              CPU / nice / memory / jetsam,
 Settings (VedettePrefs) ── prefs plist + "com.udevs.vedette.prefschanged" ─▶ journals + receipts,
 vedette-nicectl (dpkg hooks) ── request files + nice/resource notifications ▶ drift + catch-up timers,
                                                                              heartbeat (notify state)
```

* **`vedetted`** (`/usr/libexec/vedetted`, LaunchDaemon `com.doimty.vedetted`,
  `RunAtLoad`, `KeepAlive`, `Nice 5`, `LowPriorityIO`). `main.mm` only calls
  `VDTEngineStart()` and `dispatch_main()`. All work runs on one serial
  utility-QoS queue.
* **`VDTEngine.mm`**: the 1.1.15 `Vedette.xm` runningboardd pipeline,
  moved almost verbatim (reload, self-report fast path + trailing catch-up,
  retire, nice retry, resource retry, restore/removal handshakes), plus the
  new resident part at the end of the file.
* **`Vedette.xm`** is now a forwarder. It never reads prefs, never scans PIDs
  and imports no policy syscall (CI checks `nm -u`).
  * In every injected process except Settings and vedetted it posts
    `com.udevs.vedette.notify-pid` with the pid, the same as before.
  * In `runningboardd` it installs an **optional** hook on
    `-[RBProcess _applyState:]`. The hook is installed only if the class
    exists, the method returns void and takes one object, and `rbs_pid`
    exists. After `%orig` it enqueues the pid on a private queue, which sets
    the notify state of `com.doimty.vedette.process-state` and posts it
    (same-pid bursts within 50 ms are merged). On load it also posts
    `com.doimty.vedette.forwarder-ready`.
* Unchanged for compatibility: the prefs plist and its format, all
  notification names, the receipt files, the Settings bundle and
  `vedette-nicectl`.

## What moved, what is new

| Concern | ≤1.1.15 | 1.2.0 |
|---|---|---|
| Policy engine | inside runningboardd | `vedetted` (root daemon) |
| Re-verification | never | drift check every 30 s (managed instances only) + catch-up scan every 120 s |
| Nice changed externally | `conflict`, given up forever | **drift**: the configured value is set again; the first original stays the restore baseline; `driftCount`/`lastDriftValue`/`lastDriftAt` go in the receipt |
| Retries | 3 attempts (0.5 s, 2 s) | exponential backoff 0.5 s → 60 s, no cap, until the instance exits or the rule changes (nice and memory/jetsam) |
| Boot token | `kern.boottime` (moves when the clock is set) | `kern.bootsessionuuid`; a ≤1.1.15 journal from **this** boot is migrated once; legacy receipts are still accepted |
| RunningBoard re-banding | not observed | forwarder → re-apply resource and nice rules for that pid |
| Processes that never report | only seen when something else triggered a scan | first RunningBoard state change, plus the 120 s catch-up scan |
| Engine liveness | none | heartbeat (notify state) + status line on the root settings page |
| Protected targets | partly by name | launchd, runningboardd, vedetted, Settings: checked in the target resolvers, the CPU identity callback, nice `protectedRule` and the resource backend |

### Drift check (every 30 s; hidden pref `engineDriftInterval`, 10–600)

* Updates the heartbeat state.
* Nice: `vdt_nice_verify_managed()` re-runs the transition for each
  journal-backed instance whose rule is still enabled. That costs the
  identity check plus `getpriority`; it writes only if the value moved. An
  instance waiting on a backoff deadline is skipped. If nothing changed, the
  receipt is not rewritten and no notification goes out.
* Memory/jetsam: `vdt_resource_verify_managed()` re-reads only instances with
  a durable record (`memlimit` / jetsam priority) and applies again if a
  verified value moved. The receipt is published only if a kernel call ran.
  An identical journal is never rewritten.
* No `proc_listpids`, no LaunchServices, no prefs reload.

### Catch-up scan (every 120 s; hidden pref `engineScanInterval`, 60–3600)

This is the existing `reconcile_unreported_processes_sync()` full scan, now
periodic. It picks up daemons that do not link Security.framework, apps on
the roothide blacklist, and coalesced launches.

### RunningBoard state changes

`handle_process_state_pid_sync()` costs one `proc_pidinfo` per event:
* If the pid+start instance is new, it is resolved once (this doubles as a
  launch signal).
* Otherwise it is acted on only if the engine manages that pid. Every write
  still passes the pid + start-time + executable-path identity guards.

### Deleted rules

The resource journal handles memory/jetsam restoration (cause 7):
* On every reload or scan, `vdt_resource_reconcile` restores any captured
  original whose saved intent was revoked.
* A target that is still observed but lost a section takes the revoke path in
  `vdt_resource_apply`.

The CPU retire pass only retires CPU, and a comment there now says so.
Existing native tests cover rule deletion → restore.

## Packaging

* Theos tool subproject `vedetted/`, signed with `vedetted/Entitlements.plist`:
  nicectl's set plus `com.apple.private.memorystatus`,
  `com.apple.private.kernel.jetsam`,
  `com.apple.private.kernel.override-cpumon` and
  `com.apple.private.coreservices.canmaplsdatabase`. Inside runningboardd
  these calls used runningboardd's own rights. A root daemon is expected to
  pass the kernel's uid-0 checks, but **this has not been verified on
  iOS 15.1.1**. See the risks below.
* Launch job location:
  * RootHide: `<jbroot>/Library/LaunchDaemons/com.doimty.vedetted.plist`, with
    `ProgramArguments` `/usr/libexec/vedetted` (jbroot-relative; RootHide's
    launchctl and boot loader resolve it).
  * Rootless: `/var/jb/Library/LaunchDaemons/...`. `ci/stage_release.py`
    rewrites the program path to `/var/jb/usr/libexec/vedetted`.
* `postinst`, in this order:
  1. Migrate rules.
  2. `nicectl resource-resume` / `resume`.
  3. `killall -9 runningboardd` (stops any 1.1.x engine and loads the
     forwarder).
  4. `launchctl unload` + `load -w` of the job (`bootstrap system` as a
     fallback), then `launchctl list com.doimty.vedetted` to report the result.
* `prerm remove`: `nicectl resource-restore-for-removal` and
  `restore-for-removal` while the engine still runs, then unload the job.
  `prerm upgrade` only unloads it.
* Version 1.2.0. CI verifies:
  * the daemon binary (both slices, signed entitlements);
  * the launch job and its per-scheme program path;
  * that `_setpriority` and `_memorystatus_control` are imported by vedetted
    and not by the dylib.

## Tests

* The new outermost delta layer `tests/vedetted_delta.py` (fixture
  `tests/fixtures/vedetted-120-inverse.patch`) reproduces main's bytes, so
  every historical freeze/projection test keeps checking 1.1.15 exactly.
  `ui_polish_delta.without_ui_polish` subtracts it first.
* New behaviour is tested directly:
  * `test_nice_attempt.c`: backoff, no cap, mutants.
  * `test_nice_policy.c`: enabled drift is re-asserted, disabled stays a
    Conflict; mutants in `test_nice_contracts.py`.
  * `test_nice_native.mm` (macOS): unbounded backoff timeline, drift
    re-assert, drift check correction and quiet ticks, boot-session journal
    migration, restore-conflict retry.
  * `test_resource_runtime_native.mm` (macOS): no 3-attempt cap, backoff
    values.
  * `test_receipt_boot_native.py`: 1.2.0 token contract.
  * `test_vedetted_engine.py`: engine timers and leeway, a drift check that
    does not scan, the guarded hook, protected targets, packaging, and
    mocked postinst/prerm ordering, each with negative mutations.

## On-device test (iPhone 13 Pro Max, iOS 15.1.1, Dopamine RootHide)

Run as root (`sudo -i` in NewTerm/SSH). `pid` stands for the target process id.

1. **Install and check the daemon**
   ```sh
   dpkg -i com.doimty.vedette_1.2.0_iphoneos-arm64e.deb
   launchctl list | grep vedetted         # expect: <pid>  0  com.doimty.vedetted
   ps -o pid,ni,comm -p $(pgrep -x vedetted)   # NI should be 5
   ```
   Settings → Vedette: under the main switch the footer should say
   "Engine: running" (on a page opened more than about 90 s after the daemon
   stopped, it says "not responding").
2. **Nice applied.** Set a daemon or app rule (for example a daemon you can
   restart, nice 10), then:
   ```sh
   ps -o pid,ni,comm -p <pid>            # NI = 10
   ```
3. **Drift correction.**
   ```sh
   renice -n 3 -p <pid>; ps -o pid,ni,comm -p <pid>   # NI = 3
   sleep 35; ps -o pid,ni,comm -p <pid>               # NI back to 10 within ~30 s
   ```
   The rule's status/receipt now shows a drift count, and the journal keeps
   the original value for restoring. Disable the rule and the original nice
   comes back.
4. **Engine restart (KeepAlive).**
   ```sh
   killall -9 vedetted; sleep 12; launchctl list | grep vedetted   # new pid
   ```
   Rules stay in force (they are journaled). Repeat step 3 to see the drift
   check working again.
5. **runningboardd restart / fallback.**
   ```sh
   killall -9 runningboardd       # SpringBoard and apps relaunch
   launchctl list | grep vedetted # same vedetted pid: the engine never lived in runningboardd
   ```
   Relaunched apps with rules get them again: from their self-reports, the
   forwarder-ready rescan, or at worst the 120 s catch-up scan. If the
   forwarder hook did not install, `log stream --predicate 'eventMessage
   contains "Vedette"'` shows "RunningBoard state hook unavailable", and the
   drift check still restores memory/jetsam within 30 s.
6. **Memory/jetsam re-banding.** With a jetsam/memory rule on an app,
   switch it between foreground and background a few times. Check
   `/var/tmp/com.doimty.vedette.resource/` inside jbroot (nice: `/var/tmp/com.doimty.vedette.nice/`) or the rule's status
   page. The values should hold or be corrected, and a `memoryDriftObserved`
   / `priorityDriftObserved` field appears when RunningBoard moved them.
7. **Uninstall restore.** `dpkg -r com.doimty.vedette`. Then
   `launchctl list | grep vedetted` prints nothing, and the nice of managed
   processes is back to its original value.

## Known risks / unverified

* **Entitlements and permissions as a daemon** (highest risk). CPU limits
  (`proc_setcpu_percentage` / cpumon) and `memorystatus_control` set
  properties came from inside runningboardd. As root with the listed
  entitlements they are expected to work; if one fails, the receipt shows
  `write-failed`/`EPERM` and it is retried with backoff rather than
  silently dropped.
* **`-[RBProcess _applyState:]`** is a private RunningBoard method, confirmed
  in iOS 14.5 headers and assumed on 15.1.1. The hook is guarded and
  optional; the 30 s drift check is the fallback.
* **RunningBoard versus Vedette on jetsam priority.** RunningBoard may
  re-band on every transition. The engine re-asserts after each forwarded
  transition, but the kernel can briefly hold RunningBoard's value in
  between. A SET whose immediate read-back is coerced is still marked
  `unverified` and is not forced again in a loop (unchanged 1.1.15 safety
  rule).
* **Load timing at boot.** vedetted may start before LaunchServices is
  ready. Bundle-ID resolution then fails until the next catch-up scan
  (≤120 s) or the next self-report.
* **RootHide launch-job loading.** This relies on Dopamine-roothide loading
  `<jbroot>/Library/LaunchDaemons` and on RootHide's launchctl resolving the
  jbroot-relative program path. If `launchctl list | grep vedetted` is empty
  after install, run
  `launchctl load /Library/LaunchDaemons/com.doimty.vedetted.plist` from a
  RootHide shell and report back.
* **Cost.** Every 30 s, for each managed nice instance: one `proc_pidinfo` +
  path check + `getpriority`; for each managed resource instance: two
  `memorystatus_control` reads. With no rules there is no work beyond the
  timer wake-up and the heartbeat.

## CI notes

* `tests/verify_preferences_resources.py`: the `extensionConfigs` /
  `extensionIdentifier` rule-store markers are now required in the
  Preferences bundle **and the `vedetted` binary**, and must be **absent**
  from `Vedette.dylib` (the forwarder never reads prefs). Before 1.2.0 the
  check looked for them in the dylib.
* `test_independent_rules_native` `group.footer` failure is **pre-existing on
  `main`**, not caused by this branch: commit `96a1d8c` (UI polish) removed
  the "Grouping reflects saved per-process switches…" footer from
  `VDTGroupedListSpecifiers`, but the native fixture still required it. The
  same failure shows on `fix/resource-comfort-20261030` @ `dfaafab3` (an
  ancestor of `main`, run 46823770240) and on a `workflow_dispatch` run of
  `roothide-build.yml` on `main` @ `7412ef98` (run 47738205224). Since that intended UI change
  is on `main`, the fixture now asserts the first group has **no** footer
  (the empty-list group still carries its footer). The same commit renamed
  the extension nice inheritance footer to "Without its own nice settings…";
  the `nice.owner-reload` check now looks for that text (also pre-existing). The orphaned
  Localizable key is left in place; `main` itself is unchanged.
* `test_check_result_model_native` source contract was also stale since the
  `fcdf1f2` settings-page unification (pre-existing on `main`): it expected the
  check-result rows after `jetsamBandSpec` in `-specifiers`, but the memory /
  jetsam rows now live in `-vdtResourceRuleSpecifiers`. The order check now
  anchors on that call, and the CPU / nice freeze comparisons go through
  `ui_polish_delta.without_newer_layers` like every other freeze check.
* RootHide release layout requires every payload binary to link
  `@loader_path/.jbroot/usr/lib/libroothide.dylib`. The 1.2.0 forwarder no
  longer includes `roothide.h` (module autolink), so `Makefile` adds
  `-lroothide` to `Vedette_LDFLAGS` for RootHide builds only.
