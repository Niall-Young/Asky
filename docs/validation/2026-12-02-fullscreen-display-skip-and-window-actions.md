# Validation: Fullscreen Display Skip & Window Actions (2026-12-02)

## Scope
- `Packages/KulaCore/Sources/ToolService/LauncherWindowDisplayLayout.swift`: skip fullscreen-occupied displays in `target(for:displays:direction:excluded:)` and match display-covering bounds in `coversDisplay(_:display:tolerance:)`.
- `Packages/KulaCore/Sources/ToolService/LauncherWindows.swift`: detect fullscreen-occupied destination displays before moving (throwing `WindowSearchError.targetDisplayFullScreen` when all other displays are occupied, before exiting fullscreen on the source window), preserve fullscreen window migration across displays, and add `minimizeLauncherWindow`, `hideLauncherWindowApplication`, `quitLauncherWindowApplication`, and minimized badge subtitle support.
- `App/Sources/LauncherActions.swift`, `App/Sources/LauncherModel.swift`: wire `最小化窗口` (`⌃⇧ M`), `隐藏 App` (`⌃⇧ H`), `退出 App` (`⌃⇧ Q`), minimized subtitle (`已最小化`), and `targetDisplayFullScreen` status feedback.
- `App/Resources/*.lproj/{Launcher,Localizable}.strings`: updated all 8 locales.

## Executed Checks
1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - Result: PASS (`91 tests in 16 suites passed` + XCTest suites passed, including new `skipsExcludedFullScreenDisplaysAndStopsWhenNoneAvailable`, `coversDisplayMatchesFullScreenBoundsWithinTolerance`, and minimized badge assertions).
2. `python3 App/Tests/check-localization.py`
   - Result: PASS (`215 Swift sources; language parity, format arguments and static localization keys`).
3. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build CODE_SIGNING_ALLOWED=NO`
   - Result: PASS (`** BUILD SUCCEEDED **`).
