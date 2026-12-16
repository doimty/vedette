# Prewarm guard (1.2.6)

Merged from DasX 0.0.5 (crctdd, Hello3Q 2.5 parity) into Vedette as `VDTPrewarmGuard.mm`.

- iOS 15-17 only. Hooks install once in `dasd` (11 methods) and `SpringBoard` (FBSystemService openApplication); each method's signature is checked first and skipped on mismatch (one os_log line).
- Switch: root page, under "Enable Vedette", "Block background prewarm" (`prewarmBlockEnabled`, default on). The global switch also pauses it. Hooks read a cached flag refreshed by `com.udevs.vedette.prefschanged`, so toggling needs no respring. Unreadable settings keep it on.
- Same behaviour as DasX: non-`com.apple` launches from dasd are cancelled; SpringBoard drops opens of third-party apps requested by nsurlsessiond / liveactivitiesd / configd / linkd / dasd (without calling completion). Background downloads and Live Activities may be held back.
- Filter adds Executables dasd + SpringBoard. postinst/postrm restart dasd. control conflicts with / replaces com.crctdd.dasx and conflicts with cn.zqbb.stopautolaunchapps.
- Not device-tested.


## 1.2.7 (2026-12-16)
- 1.2.6 gave a black screen after a userspace reboot on an iOS 15 device (DasX alone and the base branch are fine there). 1.2.6 loaded the whole Vedette dylib into dasd and SpringBoard through Vedette.plist.
- The guard is now a separate VedettePrewarm.dylib with DasX's exact filter and DasX's `-fno-ptrauth-objc-class-ro`; Vedette.plist is back to `com.apple.Security` only.
- Settings page: toggles update cells in place (no flashing); hero icon dims while paused.

## 1.2.8 (2026-12-16)
- 1.2.7 still black-screened (iOS 15, userspace reboot). Splitting the dylib changed nothing: Vedette.plist's `com.apple.Security` filter already loads the main dylib into dasd and SpringBoard.
- The hooks are identical to DasX. The only load-time difference was the guard's constructor resolving jbroot, reading settings.plist and registering a notification in dasd/SpringBoard at boot. The constructor now only installs the hooks, like DasX; settings are read 5 s after launch on a utility queue (guard on until then).
- Engine state: owner/mode self-repair removed (user: nobody touches it).
