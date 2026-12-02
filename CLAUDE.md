# App Development Standards

Follow these rules when creating a new app or changing an existing one. When an app doesn't meet one yet, bring it in line as part of the work.

## Platform and code

- **Native code only.** Swift, SwiftUI and AppKit, built as a Swift package (`Package.swift`, no `.xcodeproj`). No Electron, web views for UI, cross-platform toolkits or scripting runtimes inside the app.
- **Liquid Glass, always.** Target macOS 26 Tahoe or later (`LSMinimumSystemVersion` 26.0, `platforms: [.macOS("26.0")]`) and use the system's Liquid Glass design: standard toolbars, sidebars and sheets, `.glassEffect`, `.buttonStyle(.glass)` / `.glassProminent`. Don't paint custom opaque backgrounds over glass.
- **Readable code.** Code should explain itself: clear names, small focused functions and types, straightforward control flow, and nothing clever where something plain works. Keep it consistently formatted in the standard Swift style (four-space indentation, sensible line lengths, related code grouped with `// MARK:` sections).
- **Useful comments.** Comment the why, not the what: intent, non-obvious decisions, workarounds, protocol or platform quirks, and the purpose of each type and non-trivial function (`///` doc comments). Keep comments short. Don't comment what the code already says (`// increment counter`), and keep comments up to date when the code changes.
- **Universal binary.** Build each architecture separately and merge with `lipo`, each with its own scratch path:

  ```bash
  swift build -c release --triple arm64-apple-macosx26.0 --scratch-path .build/arm64
  swift build -c release --triple x86_64-apple-macosx26.0 --scratch-path .build/x86_64
  ```

  (`--arch arm64 --arch x86_64` breaks on packages with build plugins.)
- **Dependencies: MIT-compatible licenses only** (MIT, BSD, ISC, Apache 2.0, zlib). Never GPL, LGPL, AGPL, MPL or unlicensed code. Prefer Apple frameworks; add a package only when the system can't do the job, and say why in the commit.

## Identity and copyright

- **Bundle ID:** `com.advandz.<appname>`, lowercase, words run together (`com.advandz.remotecontrol`, `com.advandz.server`). Never change it after release: it holds the user's preferences, Keychain items and update identity.
- **Copyright in the bundle:** `NSHumanReadableCopyright` = `Copyright © <year> Advandz Technologies, LLC.`
- **Header on every source file** (Swift, scripts, `Package.swift` after the tools-version line):

  ```swift
  //
  //  FileName.swift
  //  App Name
  //
  //  Copyright © 2026 Advandz Technologies, LLC.
  //
  ```

  Scripts use the same block with `#`. Markdown files end with the copyright line (see README below).
- **License:** MIT, in `LICENSE` at the repository root, copyright Advandz Technologies, LLC.

## Icon

- One **Icon Composer** document, `Resources/AppIcon.icon`, with all appearances designed: **Default (light), Dark, Clear (light and dark) and Tinted (light and dark)**. Use `fill-specializations` / `opacity-specializations` so dark and tinted variants stay legible.
- Compile it in the build script with `xcrun actool … --app-icon AppIcon --include-all-app-icons` and set `CFBundleIconName` to `AppIcon`.
- Render previews and the README icon with `ictool` (`--export-image --rendition Default|Dark|ClearLight|ClearDark|TintedLight|TintedDark`) from a `Scripts/make-icon.sh`; check every rendition before committing.

## Languages

Every app ships in: **English (source), Spanish, Spanish (Latin America), French, German, Italian, Portuguese (Brazil), Japanese and Chinese (Simplified)** (`en, es, es-419, fr, de, it, pt-BR, ja, zh-Hans`).

- No hard-coded user-facing text. Views use `LocalizedStringKey` literals (`Text("Scan")`); everything else uses `String(localized:)`. Use plural variations for counts.
- Strings live in String Catalogs: `Resources/Localizable.xcstrings` and `Resources/InfoPlist.xcstrings` (permission prompts and other Info.plist text).
- The build compiles them with `xcrun xcstringstool compile` into `.lproj` folders and adds every language to `CFBundleLocalizations`, so the standard menus are localized too.
- After changing UI text: run `Scripts/update-strings.sh` (extracts with `-emit-localized-strings` and syncs the catalog), translate every new key in every language, then `Scripts/check-strings.py`, which must pass (all keys translated, format specifiers match). Keep the same argument order across languages.
- Translate as Apple's own macOS UI does in each language (button verbs, menu wording, "Settings…" with the ellipsis).
- Check at least one non-English language in the running app: `open "build/App.app" --args -AppleLanguages '(de)'`.

## Settings

- Settings open as a **sheet on the main window**, never a separate Settings window or scene. Replace the menu item: `CommandGroup(replacing: .appSettings) { Button("Settings…") { … }.keyboardShortcut(",") }`, opening the main window first if needed.
- The sheet switches panes with a **row of icon buttons** (SF Symbol above a short title, accent-highlighted when selected), like the classic macOS preferences toolbar. Not tabs, not a sidebar.
- A **Done** button (`.glassProminent`, `.defaultAction`) closes it.

## Updates

Every app updates itself from its **GitHub releases**, with signature verification. Copy `Updater.swift`, `UpdateSigning.swift` and `Scripts/sign-update.swift` from Remote Control and change the names.

- Checks shortly after launch and once a day, plus **App Name → Check for Updates…**. The prompt shows the release notes with **Install Update**, **Later** and **Skip This Version**.
- Reads the repository's version tags (`vX.Y.Z`, pre-releases ignored), downloads only over HTTPS from GitHub, and installs only when the DMG's **Ed25519 signature** matches the public key compiled into the app. The signed message includes the version so old images can't be replayed. It also checks the bundle ID, version and code signature of the app inside, then swaps it in place and relaunches.
- No `.sig` on the release, or an app folder that isn't writable → send the user to the release page instead.
- Each app has its own key pair. The private key lives outside the repository in `~/.com.advandz.<appname>/update-signing.key`, is never committed and must be backed up. `build-app.sh` signs the DMG when the key exists.
- Test with a local feed (`<APP>_UPDATE_FEED=http://127.0.0.1:PORT`, accepted only from the environment, never from preferences): a signed newer version must install; a replayed or tampered one must be refused.
- The repository must be **public**, or the updater can't see releases.

## Build and release

- `./build-app.sh` builds the universal, ad-hoc signed `build/<App Name>.app` and `build/<App-Name>-<version>.dmg` (app plus an `/Applications` shortcut), and signs the DMG.
- Release: set `CFBundleShortVersionString` (three parts, `1.0.0`) and `CFBundleVersion` in `Resources/Info.plist`, run the build, commit, tag `vX.Y.Z`, push, and publish with **both** files:

  ```bash
  gh release create v1.0.0 build/App-Name-1.0.0.dmg build/App-Name-1.0.0.dmg.sig --title "App Name 1.0.0" --notes-file notes.md
  ```

- `swift test` must pass before committing.
- Always test the built `.app`, not the bare binary: Info.plist keys (Local Network, Bonjour, localizations) only apply to the bundle.

## Git

- **Commits follow [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/):** `<type>(<optional scope>): <description>`, with an optional body and footers.
  - Types: `feat` (new feature), `fix` (bug fix), `docs`, `style`, `refactor`, `perf`, `test`, `build`, `ci`, `chore`, `revert`.
  - The description is short, imperative and lowercase, with no trailing period: `feat(updater): verify release signatures`, `fix(vnc): handle desktop resize`, `chore(release): 1.0.1`.
  - Breaking changes get `!` after the type or scope and a `BREAKING CHANGE:` footer.
- **Branches follow [Conventional Branch](https://conventionalbranch.org):** `<type>/<description>`.
  - Types: `feature/`, `bugfix/`, `hotfix/`, `release/`, `chore/`.
  - Lowercase letters, numbers and hyphens only (dots allowed in release versions), with no leading, trailing or repeated hyphens: `feature/settings-sheet`, `bugfix/zrle-decoding`, `release/v1.0.1`.
  - Add the ticket number when there is one: `feature/issue-42-multiview`.
  - `main` is the trunk; do work on a branch and merge it back.

## README and DEVELOPER

Documentation is split by reader.

**`README.md` is for the people who use the app**, not developers. Keep it short, concise and easy to understand for the average Mac user: plain words, no jargon, no build steps or code internals. Someone who has never used Terminal should be able to download, install and start using the app from it alone. In this order:

1. Centred icon (`Resources/AppIcon.png`, 256 px, shown at 128), app name as the title, and a one-sentence description of what the app does for you.
2. A screenshot that follows the reader's appearance: `<picture>` with `docs/screenshot-dark.png` for `prefers-color-scheme: dark` and `docs/screenshot-light.png` as the default.
3. Sections, only as needed: **Features**, **Install** (step by step: download the DMG from Releases, drag to Applications, macOS 26 requirement, any permission prompts and what to allow), **macOS Gatekeeper** (what to do when macOS blocks the app), **Use** (how to do the main tasks), **License**.
4. A last line linking developers to the other file: `Want to build it yourself or contribute? See [DEVELOPER.md](DEVELOPER.md).` (place it just before License).
5. Ends with: `Copyright © <year> Advandz Technologies, LLC. Released under the [MIT License](LICENSE).`

Bullets and short steps over paragraphs. No internal status notes, test results or implementation details.

**`DEVELOPER.md` holds everything for developers**: requirements (Xcode 26, `xcode-select`), building and compiling (`build-app.sh`, the universal build), tests, project layout, translations workflow, the icon, update signing keys, releasing, command-line and debug flags (`--demo`, `-AppleLanguages`, update feed overrides), how it works internally, and known limitations. It starts with the app name and a one-line pointer back to the README, and ends with the same copyright line.

Screenshots never show real machines, names or addresses. Give each app a `--demo` launch flag with made-up sample data that does no network access, saving or update checks, plus `--light` / `--dark` to force the appearance. Capture the window without its shadow: `screencapture -o -x -l <window id>`.

---

Copyright © 2026 Advandz Technologies, LLC.
