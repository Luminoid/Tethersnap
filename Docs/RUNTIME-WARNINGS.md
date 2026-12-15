# Runtime warnings

## App Intents registration on macOS 27.0.1

AppKit can log `Error registering app with intents framework` at launch, alongside `NSCocoaErrorDomain` code `4097` for `com.apple.linkd.autoShortcut`.

This occurred with local ad hoc builds of 0.3.0 and 0.4.0 launched through Launch Services with an isolated home directory. Both opened the browser window and quit normally. Tethersnap defines no App Intents. If the window fails to appear, check the [app log](../README.md#debugging) for a separate startup error.
