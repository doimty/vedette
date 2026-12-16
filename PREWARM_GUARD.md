# Prewarm guard (1.2.6)

Merged from DasX 0.0.5 (crctdd, Hello3Q 2.5 parity) into Vedette as `VDTPrewarmGuard.mm`.

- iOS 15-17 only. Hooks install once in `dasd` (11 methods) and `SpringBoard` (FBSystemService openApplication); each method's signature is checked first and skipped on mismatch (one os_log line).
- Switch: root page, under "Enable Vedette", "Block background prewarm" (`prewarmBlockEnabled`, default on). The global switch also pauses it. Hooks read a cached flag refreshed by `com.udevs.vedette.prefschanged`, so toggling needs no respring. Unreadable settings keep it on.
- Same behaviour as DasX: non-`com.apple` launches from dasd are cancelled; SpringBoard drops opens of third-party apps requested by nsurlsessiond / liveactivitiesd / configd / linkd / dasd (without calling completion). Background downloads and Live Activities may be held back.
- Filter adds Executables dasd + SpringBoard. postinst/postrm restart dasd. control conflicts with / replaces com.crctdd.dasx and conflicts with cn.zqbb.stopautolaunchapps.
- Not device-tested.
