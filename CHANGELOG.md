# Changelog

All notable changes to ezCORE are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Fixed
- Replaced the default white iOS launch placeholder with the Orbit dark backdrop (`#060B14`) and the ezCORE lockup at 1x, 2x, and 3x scales so iOS launch matches the app theme and passes App Store validation without launch-image warnings. [ios]
- Recorded the `macos-arm64` artifact pin for `zigzag` (Master System / Game Gear) and refreshed the 1.0 `macos-arm64` core pins (`pocketbit`, `advancebit`, `nesbyte`, `joystick`, `zigzag`) from Xcode 27.3 builds; `joystick` now passes `SILENT=1` on macOS so Apple's `/usr/bin/make` 3.81 builds it cleanly. [macos]
- The iOS runtime build now compiles `ezcore_audio.c` as Objective-C with Apple audio frameworks (`Foundation`, `AVFoundation`, `AudioToolbox`, `CoreAudio`) and builds only the `ezcore_runtime` library target; `pocketbit` keeps bare `CC` for SameBoy's iOS sub-make and `advancebit` records its pure-interpreter iOS flag (`-DUSE_LUA=OFF`). [ios]
- Both Apple runners now call `textures.register(texture)` when registering the shared video texture bridge so macOS and iOS targets compile cleanly under current Xcode toolchains. [ios, macos]
- Video frames on iOS and macOS now advance to each newly published buffer instead of repeating the first presented frame, and audio playback resumes when an output route changes or the player node pauses without stopping the audio engine. Debug builds on macOS also retain outbound network access inside the sandbox. [ios, macos]
- Launching a game whose saved core is not installed now picks an installed core for that game's system before falling back by file extension, so `.bin` and `.exe` games do not start under another system's core. Importing games likewise prefers an installed core, then a core available on the current platform, over cores marked absent for the platform. [ios, android, macos, linux, windows]
- Closing the player screen directly while play time is running no longer notifies listeners during widget teardown. [ios, android, macos, linux, windows]
- PlayStation executables with the `PS-X EXE` header are recognised as PlayStation games at import instead of being rejected as invalid `.exe` files, while DOS `MZ` executables remain recognised as DOS and unrecognised `.exe` files stay rejected. [ios, android, macos, linux, windows]
- Leaving a game can no longer crash the app while its last picture is still being read. [linux, windows]
- Synced snapshots created independently under the same name on multiple devices now converge to the same slot assignment in any merge order without losing either snapshot. [ios, android, macos, linux, windows]
- Games on Android run on their own thread, as on Linux and Windows, so a busy screen in the app no longer makes a game stutter. [android]
- A game goes on when the sound device goes silent, for example when a headset disconnects or another app takes the sound. It used to stand still for good. [android, linux, windows]
- "Load snapshot" in the pause menu loads the newest save. It took the autosave whenever there was one, however old, so a game could go back further than you asked for. [ios, android, macos, linux, windows]
- A save made inside a game reaches the disk when the game pauses, when you switch to another app and with every snapshot. It used to be written only when you left the game, so it was lost when a phone closed ezCORE in the background. [ios, android, macos, linux, windows]
- A crash while a snapshot is written no longer damages the one it replaces. [ios, android, macos, linux, windows]
- Looking up covers finds them. It asked for the file's name in small letters, which the public collection never has. [ios, android, macos, linux, windows]
- With two controllers, one that disconnects lets go of its own buttons and leaves the other alone. A controller that is alone when a game starts is always player one, and Select on one controller with Start on another no longer opens the pause menu. [ios, android, macos, linux, windows]
- Games start on Android phones and on the iPhone. The Android build changed the core files after they were recorded, and the iPhone app lacked the runtime and looked for its cores outside the app, so both refused to play. [ios, android]
- First start: each choice under "Pick a look" shows its own arrangement. When a game needs a system that is not installed, the list says whether you can install it. [ios, android, macos, linux, windows]
- The small picture of a snapshot, and the picture behind the pause menu, show the last moment of the game instead of one a frame or two older. [linux, windows]
- New Game Boy Color games open in the Game Boy core instead of the Game Boy Advance one. Games already in the library keep their core, and with it their snapshots. [ios, android, macos, linux, windows]
- Sound comes back after headphones are plugged in or pulled out during a game, and after a call or an alarm. [ios, macos]
- Privacy, the terms of use and the DMCA policy open inside the app. On phones and tablets those links did nothing. [ios, android, macos, linux, windows]
- A game goes on when you come back to ezCORE. Switching to another app or window paused it for good: the picture stood still and "Resume" did nothing. [ios, android, macos, linux, windows]
- The display no longer dims or sleeps during a game. In the pause menu it stays on for a minute. [ios, android, macos, linux, windows]
- Snapshots, screenshots and the "Continue playing" cards show the game again. On Linux and Windows, and on Android when the game draws straight to the screen, their pictures were saved black. A game's page now shows each snapshot's picture too. [android, linux, windows; page: all]
- Speed can be changed in the pause menu with left and right on the Speed row, by keyboard or controller, and its 1x, 2x and 4x buttons are wide enough to read. [ios, android, macos, linux, windows]
- One message at a time: saving no longer shows two, a resumed game no longer adds "Loaded auto", and a message is as wide as its text instead of the whole window. [ios, android, macos, linux, windows]
- The first screens, the library background and the scan picture no longer show a hard line or box edges around the planet. [linux]
- Games for home consoles no longer vanish from the library. On a tablet held sideways, and in a desktop window as low as a common laptop screen, NES, Master System and Atari 2600 games were counted but not shown. [ios, android, macos, linux, windows]
- The library, the empty shelf and a game's page work with only a keyboard or a controller. The first arrow selects the main button or the selected game, Enter uses it, and the bar at the bottom names the outlined game. Focus no longer slips onto controls hidden behind an opened page or the pause menu, and it returns to the game you left. [ios, android, macos, linux, windows]
- Escape in the library's search field clears it and goes back to the games. [macos, linux, windows]
- A version number in a file name keeps its dot: "Vell Run 2.5", not "Vell Run 2 5". [ios, android, macos, linux, windows]
- System cards show the system's short name instead of the name of a picture file. [ios, android, macos, linux, windows]
- A game that stops responding no longer takes ezCORE with it. Leaving it could freeze the whole app on Linux and Windows, and took half a minute elsewhere. You now get back to the library within a few seconds, with a note that ezCORE must be reopened before the next game. [ios, android, macos, linux, windows]
- Zipped games work. A zip that holds one cartridge game is added and started like the game itself, and a zipped and an unzipped copy count as one game with the same saves. Before, a zip was refused, and no system could open one. The zip stays as it is; ezCORE unpacks the game into its own folder when it starts. A zip that is damaged, locked with a password or holds several games is refused with the reason. [ios, android, macos, linux, windows]
- Atari 2600 and Master System games that end in `.bin` can be added again. They were refused because a system that cannot be played yet uses the same ending. [android, macos, linux, windows]
- After a scan the main button is selected, so Enter or a controller's A adds the games. It did nothing until you had found the button yourself. [ios, android, macos, linux, windows]
- A file that cannot be added is now shown after a scan with the reason in plain words, instead of being left out. [ios, android, macos, linux, windows]
- A signed macOS build keeps its permissions and can load its cores. The release signing step signed the app in one pass, which left the bundled cores unsigned and dropped the sandbox, network and file grants the app is designed for, so a signed build could neither reach the network nor open a game. Each core, the crash-protection helper, the runtime and finally the app are now signed in that order with the app's own entitlements, the file checksums the app verifies are updated to the signed cores (a core changed afterwards is still refused), and every signed file is verified before the app is archived. The crash-protection helper is included in the bundle, the cores that use a recompiler get the JIT grant, exporting a cheat file can write to the location you pick, and notarisation runs only when its credentials are set. [macos]
- The installed Linux app loads its own runtime library at startup instead of printing "cannot open shared object file" and depending on another part of the app to load it first. [linux]
- A touchpad, touch screen or drawing tablet is no longer taken for a controller on Linux. It could press directions in menus and games and take the place of player one. [linux]
- Network requests work in release builds on Android and macOS. The release Android manifest had no internet permission and the macOS release entitlements had no network client grant, so every cover lookup, core download and update check failed in a shipped build while debug builds worked. [android, macos]
- Controllers on iOS, macOS and Android now behave like the desktop ones: every connected pad is followed with its own player number (the first pad is player one, two pads of the same model are two players, and a pad that comes back takes the lowest free number), the stick sends its analog position as well as its direction, up and down are no longer swapped on Apple systems, and Android reads the L2/R2 triggers however a pad reports them (as buttons or as analog axes). Unplugging one pad now releases only that pad's held buttons and leaves the others playing, instead of clearing every pad and reporting no controller while one is still connected. [ios, android, macos]

### Changed
- The Cores screen (formerly Systems) now uses one status model shared by cards, phone rows and the detail panel so they never disagree, groups cores under human-readable system headings, shows clean version numbers without commit or pre-release build strings, and hides held cores and cores without a build for the current device from the catalog. [ios, android, macos, linux, windows]
- First run now includes a system setup step that installs the cores you choose before moving on to add games, showing live progress and any error in plain words. [ios, android, macos, linux, windows]
- Navigation and screen titles now use Cores (formerly Systems) and Saves (formerly Capsule). [ios, android, macos, linux, windows]
- Installing a core from a file now picks a single `.ezcore` (or `.zip`) package archive instead of a folder, validates the manifest, licence, platform build, library and checksums in one pass, and reports every problem in one plain message without raw file paths or checksum strings (saying "failed verification" when a checksum does not match). [ios, android, macos, linux, windows]
- Curated the bundled iOS core set to interpreter-viable systems with per-core size caps under the 150 MiB install budget, marking DreamArc, DualVU, LRPS2, TwinSH, and PortComp absent on iOS. [ios]
- Extended the debug/profile self-check runner to accept real-content JSON plans (`EZCORE_SELFTEST_PLAN` or `--selftest-plan`) with custom core, content, frame count, input, checks, and verdict output path while keeping the synthetic plan as the default fallback. [linux]
- One Supporter purchase, paid once, replaces the Diamond subscription in the App Store and Google Play builds. Tips stay. Neither unlocks anything, and a former member keeps the badge. The accent and credits switches, which did nothing, are gone. [ios, android]
- Builds from the stores no longer mention a way to pay outside them; every other build shows the sponsorship page and sells nothing. [ios, android, macos, linux, windows]
- Play time is now recorded while a game really runs, so the game page and the List show a real figure instead of a dash. Only time actually spent playing counts -- not the pause menu, not a game left in the background -- it is written about once a minute and when you leave, so a crash loses at most a minute, and fast-forward counts as real time. It is kept with the game's saves, so removing a game keeps or drops it exactly as it keeps or drops them. An unknown figure is left out rather than shown as a dash. [ios, android, macos, linux, windows]
- The pause menu has a Speed row with 1x, 2x and 4x side by side, chosen with left and right on keys or pad or with a tap. The speed applies at once and the menu stays open; a small pill shows the speed while you play, and a tap on it returns to 1x. The hold and toggle fast-forward bindings use the last speed you chose, and a core that cannot keep the chosen speed says the speed it reached instead of pretending. [ios, android, macos, linux, windows]
- The pause rows now follow how often they are used -- Resume, Save, Load, Speed, Cheats, Controls, Restart, Quit -- and Restart is in the phone menu too, asking first with the safe choice selected. Saving answers at once with the slot it wrote and when, plus Undo for six seconds if it overwrote a slot; loading offers Undo load, which returns to the moment before. [ios, android, macos, linux, windows]
- Snapshot cards read the same everywhere -- pause menu, game page and Capsule: picture, slot and when -- and open the same Load, Rename, Lock and Delete menu on a long press, a right click or the options button. A locked snapshot is never overwritten by a save. [ios, android, macos, linux, windows]
- The game page leaves out facts it does not know instead of showing a dash, its From start button says the autosave stays, and leaving a game returns to the cover you started from with its updated picture and play time. [ios, android, macos, linux, windows]
- The side rail and the bottom bar are now one floating navigation bar: Library, Systems, Capsule and Settings, with Add games beside it. It stands centred in the top row of a wide window, floats at the bottom of an upright phone or tablet with lists scrolling on underneath, and is a column of icons at the left edge of a sideways phone. Pages get the full width of the window. The highlight glides between stops, or changes at once with reduced motion. Keyboard, controller and screen reader all reach every stop, and an amber dot marks Systems when a system in your library still needs a file. Messages now stand just above the bar, and the 3D shelf has games on both sides of the chosen one on desktop too. [ios, android, macos, linux, windows]
- The side rail and the bottom bar are now one floating navigation bar: Library, Systems, Capsule, Settings and a separate Add games button. It sits in the top row on a wide window (centred between the wordmark and the status corner; on a television the page title takes the left and the clock the right), floats at the bottom on a phone or an upright tablet, and stands at the left edge, icons only, on a sideways phone. The selected stop is a blue highlight that glides between stops and is lit from below like the planet behind the library, and it changes place without gliding when reduced motion is on. The page gets the full width back (the rail took 104 px, 136 on a television), every list and the library's dock end above the bar, and a toast appears above it. On an upright phone the bar slims to 58 px while a list scrolls down and returns on a scroll up, at the top or on a page change, never while a screen reader is on. The bar is a row of real focus stops: up from a page reaches it, down returns to exactly where you were, and B on a page with nothing to close goes to it. Its names grow with the text size up to what fits, nothing is cut at 2.0, and a phone shows the full name on a long press. An amber dot marks Systems when a system in your library needs a BIOS file that is missing. On the smallest phone the 3D shelf no longer cuts the front cover's frame, and Resume fills the width beside More when the dock shows no title. [ios, android, macos, linux, windows]
- The Add games source step's small heading now reads "Folders, files or a drive" instead of "Point at a folder", since files can be picked and dropped too. [ios, android, macos, linux, windows]
- The Add games source cards wrap their title and description and grow to fit instead of cutting them with an ellipsis, so a small phone at a large text size reads every card whole. [ios, android, macos, linux, windows]
- The Add games back control keeps its drawn circle but its hit area is now the 48 x 48 minimum, so a tap near its edge (finger, mouse or pad) still goes back. [ios, android, macos, linux, windows]
- Add games names a game by one rule, in Review and in the stored library entry: a title the library already holds for it wins (unless it is only the file name an old library kept), then its file name with the tags, version and extension gone, and a cartridge's own header title only when the file name is no title at all, because a header reads worse than a good file name. A name that already has spaces is a written name and keeps its hyphens, dots and capitals; a name with no space gets its separators turned into spaces; only an all-capitals or all-small name is re-capitalised, with Roman numerals kept as numerals and small words kept small; a disc, side or tape tag stays so two parts of a game never share a name. [ios, android, macos, linux, windows]
- The Review summary's buttons are pressable again when the list is short: the panel and the list share a row instead of the panel hanging outside a fixed-height stack. [ios, android, macos, linux, windows]
- Add games shows a back control on every step. It answers a mouse or a finger, a keyboard (focus it and press Enter) and a controller (d-pad to it, A), and during a scan it stops the scan instead of leaving. [ios, android, macos, linux, windows]
- Add games keeps one focus owner on its source cards: hovering a card moves the single focus glow to it instead of lighting a second one, and the Removable drive card is disabled when no drive is connected. The copy only mentions a controller when one is connected. [ios, android, macos, linux, windows]
- Add games can take files dropped onto its window on macOS, Windows and Linux: dropping one file, several files or a folder starts one scan of everything dropped, with a ring drawn over the page while the drag is over it. A drop while a scan is already running is ignored, with no ring, and a drop on Review adds the new files to the list instead of throwing it away. The drop support comes from `desktop_drop` (Apache-2.0), which is listed with its dependencies in `THIRD_PARTY_NOTICES.md`. [macos, linux, windows]
- The Add games source step offers an "Add files" card for picking one or several game files, next to the folder and drive cards. [ios, android, macos, linux, windows]
- Add games keeps its scan's counter and log readable while a big folder runs: the rows are collected in one list and the page repaints at most ten times a second, with the last rows always shown when the scan ends, and Review looks its titles up in one index of the library built when the scan starts instead of walking every game for every row. [ios, android, macos, linux, windows]
- Add games no longer leaves you on a finished scan when the folder held nothing: the file counter moves while the scan runs, and an empty folder says so and offers another one instead of opening a review page with zero games. [ios, android, macos, linux, windows]
- The offer to create the ezCORE ROMs folder names the full path it will create before you agree, lets you put the folder somewhere else, and warns when that place is synced by OneDrive, iCloud Drive, Dropbox or Google Drive. [ios, android, macos, linux, windows]
- Add games Review names each game instead of its file: the extension, underscores, region and revision tags, dump flags and version tags are dropped, a title the library already holds wins over the file name, and a GBA cartridge's own header title is read at import and shown when it has one. [ios, android, macos, linux, windows]
- Every screen is usable at every window size and text size. On a phone held sideways the game picture now keeps to the middle between the controls (the d-pad and B no longer sit over it), and on an upright phone the picture runs full width, centred, above the controls instead of hugging the left edge. The small Select, Menu and Start pills answer a thumb across 48 px. The game page has one favourite control, its secondary buttons stack instead of being cut on a narrow phone, and an upright tablet keeps them in a readable column. A capsule row grows with its wrapped title and time, a core's system list wraps instead of being cut, and the systems panel shows a fade when it scrolls. Snapshot labels in the pause menu are 12 px, and on a short phone the pause sheet fades its bottom edge while there is more below. Cheats buttons keep a 48 px height and grow with a wrapped label, and the first-run look cards scroll clear of Continue. On a television the whole interface now honours the 18 px text floor and the 64 px title-safe area, and Settings names the control of the input you are using ("the V key", the pad's View button, or the look switcher) instead of always saying "the V button". [ios, android, macos, linux, windows]
- The touch controls now also step aside when a controller is used on a platform that reports the pad only with its first input, such as XInput on Windows or evdev on Linux: any pad button or stick event counts as connected, and a touch on the picture or an announced disconnect brings the overlay back. The setting is named "Hide touch controls when a controller is connected" and stays on by default. [ios, android, macos, linux, windows]
- A core is now always given absolute folders for its own files, never a relative path or the directory the app was started from: the system and save folders are resolved to absolute paths once, so a launcher that passes "../system" no longer sends a core's files next to whatever started the process, and a core that asks where its own library is gets that path instead of a refusal. A core that wrote its configuration into the working directory now writes it beside the system folder it was given. The system folder itself is unchanged, so BIOS files are still found exactly where they were. [ios, android, macos, linux, windows]
- The play harness's input check compares a run against a control run of the same route without one event, instead of one frame before a press with one frame after its release. Any animation between the two used to count as a reaction, and a core that reacted a few frames after the release failed; now a reaction is any frame from the press to thirty frames after the release that differs between the two runs, and a core that does not repeat itself is reported as not reproducible instead of passing. The sound check measures the sound, not the offset: its RMS is taken after a 20 Hz high-pass, so silence with a DC level and an inaudible drift of the level both fail while a tone on either passes, and the result also reports the offset. The play harness is a development tool, so the change reaches no app feature. [ios, android, macos, linux, windows]
- The Windows build can now run cores that need a GPU: the runtime creates an OpenGL context through WGL on a hidden offscreen window, hands the core a complete framebuffer to render into, and resolves every GL entry point at run time, so the runtime still loads on a machine with no GPU. Core-profile and compatibility requests are honoured through WGL_ARB_create_context, with the same version fallback the Linux backend uses. The N64 core now loads and plays on Windows. [windows]
- The Mega Drive / Mega CD core is no longer offered. Its licence requires a source offer that this release does not carry, so it is listed as a hold like the Switch and 3DS cores, and nothing is built, downloaded or bundled for it. Master System, Game Gear and SG-1000 content is unaffected. [ios, android, macos, linux, windows]
- The GameCube/Wii core is no longer offered for download or bundled, because its source contains Wii encryption keys. You can still build it and install it from a file. The app and the documents no longer say that ezCORE ships no keys: the PSP and DS cores contain some in their own source code. [ios, macos, linux, windows]

### Added
- Super Nintendo games have a bundled core on Linux and Android: SuperBit (upstream bsnes at a pinned commit) now has a recipe, lock entry and reproducible SHA-256 pins for Linux x64 and Android arm64, and its Android build disables OpenMP and links the C++ runtime statically so the library loads without `libc++_shared.so` or `libomp.so`. Verified playing SNES homebrew on Linux x64; macOS and Windows remain absent until built and verified there, and iOS stays absent under its licence policy. [android, linux]
- External runners in Settings (`Settings → External runners`) and game launch integration for user-supplied standalone emulators (Azahar for 3DS, Eden for Switch, Proton and Wine for Windows PC) and custom JSON adapter descriptors: configure local executable and user-supplied firmware or key paths, check readiness and upstream version compatibility, import or remove custom runner descriptors, launch ready games in a supervised session with crash exit reporting, and jump straight to External runners from a blocked launch. No upstream emulator binaries, firmware, or keys are downloaded or bundled. [ios, android, macos, linux, windows]
- Modular external emulator adapter layer (`lib/adapters/` and `lib/emu/external_session_backend.dart`) for launching and supervising user-supplied upstream emulators (Azahar for 3DS, Eden for Switch, and system-installed Proton/Wine for Windows PC games) as well as custom JSON-manifest adapters alongside libretro cores, with fail-closed version probing, platform and user-file readiness reporting, and exit classification shared with `SupervisorSession`. No upstream binaries, firmware, or keys are bundled. [macos, linux, windows, android]
- Saves in a folder of yours. Choose one in Settings, Storage, that iCloud Drive, Dropbox, Google Drive or another program keeps in sync, and go on on another device where you stopped. When a game was played on two devices apart, ezCORE asks which save you want, and a battery save that was replaced can be brought back from the game's page for two months. This takes the place of the save backup folder. [ios, android, macos, linux, windows]
- Titles, years, genres and covers for your games. Turn on "Look up titles and covers" in Settings, Storage: ezCORE gets the libretro project's public lists, finds your games in them on your device and downloads their covers. No file, file name or checksum is sent, everything found works offline, and nothing is requested while the setting is off. "Which game is this?" on a game's page corrects a wrong match. [ios, android, macos, linux, windows]
- Collections: your own lists of games. Put a game in one from its options, its page or the pause menu; pick a collection beside Favorites, or by tapping the library's title on phones and tablets. Rename, reorder or delete them there too. Deleting a list never removes its games. [ios, android, macos, linux, windows]
- Up to four controllers, each its own player. "Controllers and players", in the pause menu's Controls and in Settings, shows which one is which, lights the one you press and lets you change it. Each player can have their own buttons. ezCORE says which player a controller is when it connects during a game. [ios, android, macos, linux, windows]
- The iPhone app carries Apple's privacy manifest: it tracks nobody and collects nothing. [ios]
- Full screen on computers: F11 anywhere, "Full screen" in the pause menu, or "Start games in full screen" in Settings. On phones and tablets the system bars hide during a game; a swipe shows them. [ios, android, macos, linux, windows]
- One BIOS and firmware screen lists, for every core that needs a system file, each file with its state (found, missing or wrong checksum), the folder it goes in, and an Add file button that checks the file you choose and copies it in where the core looks for it. A file whose checksum does not match is refused unless you confirm, and a mismatch is only a warning: it never blocks a launch, while a missing required file still does. The screen opens from Settings and from a blocked launch, which now names the file. Each core's manifest declares these files per system with the MD5 its own documentation publishes, so a dump is checked by content, not only by name. [ios, android, macos, linux, windows]
- A core that asks the frontend to shut down -- `RETRO_ENVIRONMENT_SHUTDOWN`, which a core sends when its own main loop returns, as ScummVM does after a game is left -- is now heard. The runtime accepts the request, runs no further frame for that session, and reports it through `ezcore_shutdown_requested` (and the run loop's statistics); the game screen closes the way leaving a game does, keeping the save. Before, the request was answered "unsupported" and the core kept being called after its emulation had ended; on Windows the play harness then ended without writing its result. [ios, android, macos, linux, windows]
- A core's declared controller types can now be selected, not only listed: the runtime forwards each port's chosen device (light gun, paddle, mouse, analog pad, multitap or subclass) to the core after a game loads and whenever it changes, and a core that starts a port as 'none' finally gets the pad the game needs. The same choice is available from the play harness (a spec's `controller_devices`) and the ezview control channel (`port <1-4> <device>`). [ios, android, macos, linux, windows]
- Three more cores build for Android arm64: the N64, PlayStation and DS cores (RCP64, Geometry1, DualScreen) now compile for arm64 with their fast recompilers instead of the build computer's x86 settings, so Android gains the three systems it was missing. Every Android core now carries its C++ runtime inside the library, so none of them asks for a `libc++_shared.so` that Android does not provide. [android]
- The PS2 core builds for Android arm64 with its arm64 recompiler: the build no longer assumes an x86 host, and Android cores compile for API 24, the app's own minimum, so a function the app can use is no longer hidden at link time. [android]
- The GameCube/Wii and PSP cores build for Android arm64 with their arm64 recompilers, and the PSP, GameCube/Wii, Dreamcast, PS2, DS and ScummVM recipes name their Android outputs so a finished build can be packaged. [android]
- Fast-forward and slow motion now reach cores that limit their own speed: the runtime answers the two questions such a core asks (whether it is being fast-forwarded, and the mode and rate the frontend runs it at), so a core like the DOS one no longer throttles itself back to its own clock and cancels the frontend's speed. Slow motion is a new player speed (one frame every few), and games are told the language and player name set in Settings. [ios, android, macos, linux, windows]
- Two licence-clean Sega cores are now in the catalogue, replacing cores whose licences did not allow distribution: HexDrive for Mega Drive and Mega CD, and ZigZag for Master System and Game Gear. HexDrive is not offered yet, because no built library has been pinned and verified. [ios, android, macos, linux, windows]
- Master System and Game Gear games have a core: ZigZag ships with the app on Android, Linux, macOS and Windows. It has been played on Linux so far. SG-1000 is not offered, because no program has been shown to run on it yet. On iOS the core stays out, since its licence needs written permission there. [android, linux, macos, windows]
- Every core's settings now appear, whichever libretro call the core uses to publish them: the oldest cores (the LCD-handheld and Atari 2600 ones among them) list their options in the app like modern ones, a core can change one of its own settings, and options a core hides by context stay out of the way while keeping your saved value. A core that re-reads its settings while a game loads no longer discards the choices you already made, and a setting without an explicit default starts on its first value. A new Core options sheet, opened from a core's page, lists each option with its values and saves your pick for the core or for one game. [ios, android, macos, linux, windows]
- A core that changes its picture size, aspect, frame rate or orientation while a game runs is now followed instead of ignored: the player fits the new picture, the sound is re-timed to the new frame rate, and a vertical arcade game is turned upright. Cores that ask whether to use overscan or what refresh rate the screen targets now get an answer. [ios, android, macos, linux, windows]
- Games that save to a file instead of battery memory now keep their save: each game gets its own folder inside the save location on every target, and whatever the core writes there is backed up with the rest of the app's saves and put back before the game starts. A core that says its save states only work in the session that made them, or on the same machine or platform, no longer has them offered as savable, so a state that would load as corruption is never written. [ios, android, macos, linux, windows]
- The SNES core is now built from the maintained upstream bsnes at one pinned commit instead of a retired fork, under the product name SuperBit, and Android builds of it link with the OpenMP runtime that matches the compiler. No SNES library is pinned or shipped yet, so nothing is offered for download. [ios, android, macos, linux, windows]
- Three more cores build for Android arm64: the N64, PlayStation and DS cores (RCP64, Geometry1, DualScreen) now compile for arm64 with their fast recompilers instead of the build computer's x86 settings, so Android gains the three systems it was missing. Every Android core now carries its C++ runtime inside the library, so none of them asks for a `libc++_shared.so` that Android does not provide. [android]
- Quick save and Fast-forward controller bindings now work in the player: the button chosen in Settings triggers the same action as the on-screen and pause-menu controls, and while it is bound the game does not also receive it. A binding left unset shows Off and does nothing. [ios, android, macos, linux, windows]
- Disc images larger than 512 MiB now import and launch: each format has its own limit (8 GiB for disc and container images, 512 MiB for cartridges and descriptors), the long hash runs in small chunks instead of holding the file, files too big to copy stay where they are, and a core receives the image through a file mapping, so a 4 GiB image costs a few dozen MiB of memory instead of 4 GiB. A file still over its format's limit is refused with a message naming the limit. [ios, android, macos, linux, windows]
- Every core the catalog offers on iOS now has an iOS build path: the recipes for the GBA, LCD-handheld and Supervision cores declare the arm64 dylib, and all iOS make builds share one compiler, SDK and deployment floor read from the toolchain pin, so an upstream makefile's own iOS block can no longer replace them. A core with no iOS platform upstream records that target as unavailable with the reason instead of silently dropping it. [ios]
- The iOS core set is held to an install-size budget: `cores/ios-budget.json` records the ceiling, `scripts/ios_size_budget.py` reports each staged core and the total, and the iOS bundling scripts refuse to write frameworks when the set is over it. [ios]
- The Cores screen on iOS says in one sentence that every core is included with the app and that Apple does not allow downloading cores. [ios]
- The play harness gates three more things a player does: `reset` (a soft reset must return the core to its boot state, compared with a fresh session), `option_change` (a core option set mid-session must reach the core and change the picture) and `save_cycles` (a snapshot loaded and saved again a hundred times must reproduce every replayed frame). A spec key the harness does not know is refused instead of silently passing. [ios, android, macos, linux, windows]
- The runtime names, once per session, every frontend feature a core asks for that it does not offer yet, so the log shows what a core is missing (rotation, rumble, disc control and the rest).

- Windows cores can be built on a Linux machine with the pinned llvm-mingw toolchain, the same recipes a Windows host runs, so a Windows release no longer waits for a Windows build host. A Linux result is a built DLL, not a run one: only a Windows host can load it. [windows]
- The PSP, Dreamcast, GameCube/Wii, Saturn and both PlayStation 2 cores can be built for Windows x64. Under Wine, the PSP and Dreamcast cores load a homebrew program and draw it, and the Play! PlayStation 2 core runs one that shows no picture. The GameCube/Wii core loads but did not finish a test run, the PCSX2 core stops because it needs a PlayStation 2 BIOS, and the Saturn core was not run. None of them has run on real Windows. [windows]

- Cheats are a full feature rather than typed codes: import a `.cht` file from disk, keep the files you use in a cheat folder you can pick from later, export any game's list back to a file, and search the running core's memory for a value you can see on screen. A search narrows by equal, greater, less, changed or unchanged at 8, 16 or 32 bits, and a found address becomes a code for the formats that write plain addresses (Action Replay DS, Gecko, GBA CodeBreaker, CWCheat) which is applied through the same cheat entry point as every other code. [ios, android, macos, linux, windows]
- `ezview`, a debug player for cores built on the same runtime and run thread as the app. It shows the picture, plays the sound, takes keyboard and gamepad input, and overlays frame times, audio underruns and the core's log. A line-based control channel on standard input presses buttons, runs frames, takes PNG screenshots, saves and loads states, and reports statistics, so a core can be checked without the app. It is built only when `EZCORE_BUILD_EZVIEW` is on. [macos, linux, windows]
- ezview shows a log pane below the picture: a status line with the core, the content, the frame size, the speed, the frames run and the error count, then the newest log lines, with errors in red and warnings in yellow. `--log-pane N` sets how many lines it shows, `--label` sets the status text, and F2 hides or shows it. The `capture` command saves the whole window, picture, overlay and log pane together, so a scripted run leaves a picture of exactly what a person would have seen. [macos, linux, windows]
- `scripts/core_sweep.py` checks every built core against local test content in one run. For each core it finds files the manifest accepts, opens them in ezview, plays a short scripted session, takes screenshots, round-trips a save state and grades the run (renders, blank, no frames, load failure, crash, no content, no core). It writes a Markdown and a JSON report and keeps each run's screenshots, captured window and log. Test content stays outside the repository. [macos, linux, windows]
- `ezcore_set_log_callback` lets a host receive the runtime's and the core's log lines as they are written. [ios, android, macos, linux, windows]

### Fixed
- The library now works at every window size and text size, on all five targets. A phone in landscape, a tablet and a small desktop window each get a header with search and the current library look instead of losing them; the rail no longer draws under a sideways phone's notch, and its compact form is icons only, each still named for a screen reader. The look you pick is the look you get on a tablet and a sideways phone, the shelf cover fits above the dock even on a 320x568 phone, and the phone's look control is a pill naming the look rather than a keyboard "V" chip. At a large text size the dock grows instead of overflowing, the empty library's buttons stay above the bottom bar, the options and look sheets scroll in a short window, search types on the system keyboard on a touch phone, and the TV keeps its 64 px safe area without a second logo over the title. Key chips appear only after a keyboard has been used, never on a touch-only device. The system text size and the in-app text size now multiply instead of one replacing the other, so a phone already set to large text keeps it inside ezCORE, up to twice the normal size. Desktop windows can no longer be made smaller than 480x360, the smallest size the library is laid out for. [ios, android, macos, linux, windows]
- A release build of the app no longer ships without the native runtime library because the libretro headers were never fetched. Every build path that compiles the runtime -- the runtime's own CMake build on Linux, macOS, Windows, Android and iOS, the desktop app bundle, and `build_runtime.sh` -- now fetches the pinned libretro-common commit itself when a clean checkout has none, through one shared script that checks the commit and the header's SHA-256 and refuses anything else; when the headers are already there it uses them without network. A build host without network access still fails with the reason instead of shipping a bundle without the runtime. [ios, android, macos, linux, windows]
- The GameCube/Wii core no longer hangs right after its first frame on Linux: the GPU thread could be stopped at the end of a field before it had armed itself for that field, and its own start-up then cleared the stop, so it idled forever while the CPU thread waited for a frame nobody would run. The core now keeps the stop it was given when no field is left to run. It is a rare, timing-only hang, so it showed up mostly on a busy machine. [linux]
- A Dreamcast memory card is kept with its game instead of being shared by every game in one folder: the Dreamcast core now starts with per-game VMU cards (one card per game, in the game's own save folder), so a card is backed up and restored like any other save. A player who already had the shared card gets it copied into each game's folder on first start, before the core runs, so the saves they had are still there; the old card is left as it was, and a card the game already had is never overwritten. [ios, android, macos, linux, windows]
- A save is no longer lost when a core keeps it as a folder tree instead of one file: a GameCube memory card, a PSP SAVEDATA folder or a PS2 memory card lives in sub-folders of the per-game save folder, and the runtime used to back up only the files at its top, so the card was gone on the next start. The whole tree is kept and restored now, bounded in depth and size, with caches and logs left out, and a save too big to keep is reported in the log instead of dropped silently. A save file cut short is refused rather than restored as if whole. [ios, android, macos, linux, windows]
- A game stored in a folder whose name is not in the system's own character set now opens on Windows: a folder named 日本語 or ж used to fail with "Invalid argument", because the runtime handed those paths to the old ANSI file calls. Every path the app passes -- content, system, save and core folders -- is now UTF-8 on every platform, and Windows converts it to UTF-16 and uses the wide call instead. The play harness also receives its command line as UTF-8 on Windows. [windows, linux, macos, android, ios]
- The N64 core now plays sound: it crashed on the first audio interrupt of any game that queues audio DMA, because the AI address register kept the top byte of the pointer the game stored and the emulator indexed RDRAM far out of bounds. The address is 24 bits wide, as on the hardware. [linux, windows, macos, android]
- A battery save is no longer lost when the core reports a different save size at the next launch than when it wrote the save: the GBA core answers 1M of flash until the game first reads its save region and the cart type is known, so a save written at 32K was refused as the wrong size on the next run. A save shorter than the region is now restored at its start, while one longer than the region is still refused as a different cart revision. [ios, android, macos, linux, windows]
- The play harness's battery check compares the bytes that were saved instead of requiring both sessions to report the same region length, so a correctly restored save is no longer reported as differing when the reloading session reports a larger region. [ios, android, macos, linux, windows]
- The play harness's `unpaced_fps` now times only the core. It also counted the harness's own frame hashing, colour counting and save-state replay, so it could report a core at 69 frames per second that held 4x fast-forward. The fast-forward and real-time ratios were not affected. [ios, android, macos, linux, windows]
- The play harness's battery check now runs the whole scripted route before it reads the save memory, instead of stopping at the last button release: a game that finishes writing its save a few frames after the confirming press (µCity copies its MBC5 save banks over the following frames) was reported as having written no save at all. It also runs in a private save folder of its own, so a save left by an earlier run can no longer pass as the route's own. [ios, android, macos, linux, windows]
- A play-harness session no longer reports a false save-state failure on a core whose snapshot grows after boot: the harness reads `retro_serialize_size()` again at the save point and grows its buffer, instead of serializing into the size measured on the first frame and being refused. DOSBox-pure does this once its DOS program is mounted (511983 bytes at boot, 512064 while running), so a perfectly saveable state was reported as `retro_serialize() failed`. [ios, android, macos, linux, windows]
- A core boot test is registered only when its core library is built, so a checkout that has the test program but not the core no longer reports a test that can only fail. [linux, macos, windows]

- Looking for installed cores no longer fails when the cores folder does not exist yet. [ios, android, macos, linux, windows]
- The libretro header the runtime is built against is pinned to one commit. It used to be whatever upstream published that day. [ios, android, macos, linux, windows]
- A game no longer runs behind an empty screen when the window system refuses a video texture: the player now draws the frames itself. [linux, windows]
- Android core builds no longer pick up libraries installed on the build computer, which stopped the Game Boy Advance core from compiling on Linux. A failed core build now prints the end of its log, where the cause is. [android]
- On-screen controls now step aside while a controller is connected and come back when it disconnects, and a touch on the picture brings them back at once. A new setting, "Hide on-screen controls with a controller", keeps them on screen if the player prefers. [ios, android, macos, linux, windows]
- The Add games review no longer lets its file list run under the summary panel in a narrow desktop window; below the two-column width it stacks instead. [ios, android, macos, linux, windows]
- The Atari 2600, PSP and LRPS2 cores can be packaged again: their build recipes now name the licence file each upstream project actually ships, where the build used to finish compiling and then stop with "no upstream licence file found". [ios, android, macos, linux]
- The ezview debug player's control channel drives all four controller ports: `press`/`hold` take an optional port (1 to 4) and `release` takes the same one, so a four-pad session can be scripted and a button can never be released on the wrong player and stay held. [macos, linux, windows]
- A core that keeps its own files now has a defined place for them: with system or save folders configured it writes into them, and when a host configures none the runtime answers with the current directory made absolute instead of ".", a path that stays valid if the process changes directory later. The ezview debug player also defaults to a per-run `<out>/system` folder rather than the folder it was started from. An N64 core wrote its `mupen64plus.ini` into whichever directory a sweep ran in, which put a core's file in the repository root. [ios, android, macos, linux, windows]
- The test suite passes on any computer: the Add games screen is given its list of existing games folders, so a folder in the home directory of the person running the tests no longer changes their result. Nothing changes for players. [ios, android, macos, linux, windows]
- The runtime's macOS GPU notes no longer claim that Apple silicon has no OpenGL or that the Vulkan cores work there for free: OpenGL is deprecated on Apple hardware but present, and Vulkan needs a bundled MoltenVK. The dispatch comment now also says the Apple backend serves iOS as well as macOS. No behaviour changes. [macos, ios]
- An empty content file is now refused with the same JSON result every other refusal returns (a FAIL verdict, exit code 2 and the reason), and the play harness has tests for it and for a core that crashes mid-frame: a crash is reported as exit 9 with a JSON error, so the caller survives and only the core dies. [ios, android, macos, linux, windows]
- The core matrix no longer records a macOS PLAYS for the Game Boy core that no stored session supports: the cell returns to BUILT, the last level a dated record shows, and its row date to 2026-11-22. [macos]
- A Profile or Release build for Windows or Linux now fails when the bundle would ship without the native runtime or without a core it promises to bundle, instead of printing a warning and producing an app that cannot play. A Debug build still warns, so a checkout without the runtime headers or staged cores builds the shell for development. [linux, windows]
- Windows paths no longer lose their file name when a picker, typed path or package folder mixes `\` and `/`: game titles, watched-folder names, package ids, art-folder matching and imports copied into the managed ROMs folder now read the last segment on either separator, and the dev-checkout layout probe stops at the filesystem root instead of treating `//runtime/...` as a network share. [ios, android, macos, linux, windows]
- The Windows app links the Flutter plugin registrar it uses to register its video channel, so `flutter build windows` produces a working executable again instead of failing at the link step with three unresolved registrar symbols. [windows]
- The core catalog generator reads and writes manifests as UTF-8 on every host. On Windows it decoded them with the system code page, turned every dash into mojibake and reported an up-to-date catalog as out of date. [windows]
- The runtime configures and builds from a clean checkout without a shell step: it fetches the pinned libretro-common headers itself when they are not vendored. Its full native test suite now builds and passes on Windows, including the crash-containment host tests, and the play harness paces 4x fast-forward accurately there instead of rounding every wait up to the 15 ms system tick. [windows]
- Windows audio now describes its playback buffers with the full 48-byte `WAVEHDR`, including the driver-owned `lpNext` and `reserved` fields. The short struct let the driver write past the allocation, which made buffer preparation fail and left the game silent with an audio error it never recovered from. [windows]
- Stopping Windows audio now resets the device before closing it, so queued buffers no longer make the close fail and strand the handle. Sound also pauses and resumes repeatedly without running out of devices, and a chunk the device cannot take is dropped instead of stalling the frame timer. [windows]
- The run thread returns a control slot to the free pool when its request finishes, so pausing, changing speed, saving, loading, resetting and setting cheats keep working past the first sixty-four requests in a session. A caller still receives the result of a request whose slot was reused. [ios, android, macos, linux, windows]
- A frame that the run thread claims and then cannot copy hands its slot back, so a failed publish no longer freezes the picture after three attempts while the session reports healthy frames. [ios, android, macos, linux, windows]
- The run thread publishes its first statistics snapshot before the thread starts, leaving one writer for the sequence, so the speed, frame-time and underrun figures keep arriving instead of failing permanently after a torn read. [ios, android, macos, linux, windows]
- The player no longer hands frame pacing to the runtime-owned run thread on targets that cannot show what that thread renders. The thread publishes into its own frame ring and its own audio ring, and the player reads neither: the picture comes from a texture it pulls on demand and the sound from a PCM packet per frame. On Android, iOS and macOS the old path therefore ran the emulator with no picture and no sound. Those targets keep the per-frame timer until the thread has a publisher there. [ios, android, macos]
- Cores that ask the host for its audio device rate now receive it, and resample their output to it. A core that was not answered fell back to its own hardware clock: same-family handhelds report 2 097 152 Hz, which no platform sink will open and which is about thirty-five thousand stereo frames per emulated frame against a buffer that holds 8 192. Playback is now opened at a rate the device accepts, instead of being refused, or silently coerced to a rate the core never produced. [ios, android, macos, linux, windows]

- The play harness asks for the snapshot size after starting the first frame, so a core that initialises its engine on that frame can be checked for save states instead of being reported as having none. A core that still reports no snapshot size remains a failure. [ios, android, macos, linux, windows]
- Desktop OpenGL requests now receive a context that is current in GLX, so cores that initialise their own GL loader through GLX can use it. When a requested context version is unavailable, the runtime steps down to a supported version and finally to a default context; mobile and GLES contexts are unchanged. [linux]
- The cartridge core recognises snapshots whose filename ends with a copy index after the file type, so those copies reach the same play checks as any other file of that type. [ios, android, macos, linux, windows]
- The play harness can hand a core a separate load location while still scoring the original file, so engines that need their data expanded can start from a container. [ios, android, macos, linux, windows]
- The play harness allows a bounded settling window after loading a snapshot before it compares replayed frames. A core may keep part of a rendered frame outside the saved state, and such a frame was reported as a state mismatch. Comparison still covers the full set of frames required by the play spec, and a genuinely wrong restored state still fails. [ios, android, macos, linux, windows]
- The play harness recognises the file type of snapshots whose filename ends with a copy index after the extension, instead of refusing them. Other file types remain refused. [ios, android, macos, linux, windows]
- Loop statistics reads now retry with a bounded wait while the run thread publishes updates, so a caller waiting on a frame count cannot lose a snapshot to a brief race. [ios, android, macos, linux, windows]
- The play harness keeps collecting frame, colour and audio evidence when a core cannot write a snapshot, and reports only the save-state check as failed. Previously the whole session stopped at that point and unrelated checks were reported without evidence. [ios, android, macos, linux, windows]
- The play harness accepts the widespread `.smc` cartridge extension for Super Nintendo content in addition to `.snes` and `.sfc`. Other file types remain refused. [ios, android, macos, linux, windows]
- The play harness runs its battery-save check through the scripted input instead of stopping after the boot frames, so a save written after gameplay starts is verified. [ios, android, macos, linux, windows]
- The play harness accepts `.sv` Supervision cartridges for Watara, matching the extensions published in the core manifest. Other file types remain refused. [ios, android, macos, linux, windows]
- Battery-save detection no longer treats an erased or otherwise uniform save-memory region as a gameplay write. A save must contain at least two distinct byte values to pass the round trip. [ios, android, macos, linux, windows]

### Changed

- The player runs on the runtime's own run thread by default on Linux and Windows: the thread is paced by the audio device's clock, the runtime opens and owns the sound device, and neither a frame round trip nor a per-frame PCM packet crosses into Dart; the hidden `player.frameLoop` setting still selects the per-frame timer for one release. [linux, windows]

### Removed

- Removed four catalog cores that were build recipes only: three used
  non-commercial upstream licences and one used a GPL-2.0-only licence that
  cannot be combined with the application. Their manifests, build recipes,
  catalog entries, artwork and matrix rows are gone. No binary from them was
  ever distributed. [ios, android, macos, linux, windows]

### Added

- A plain `flutter build windows --release` or `flutter build linux --release` now installs the C runtime, the crash-containment host and every core the platform promises to bundle beside the app executable, so the bundle runs without a separate copy step. [windows, linux]
- Four players: a controller's events now carry the port it drives, so a second pad is player two instead of a copy of player one. The player routes buttons and sticks per port, remembers which pad holds which port across hot-plug and reconnect, and refuses a port outside 0-3 before it reaches the core. Per-game remaps override per-core ones, held buttons can be set to turbo (repeating until released), and the play harness reads a spec event's `port` so one spec drives all four ports and reports each event's port. [ios, android, macos, linux, windows]
- A build recipe for a GPL-3 libretro core from a pinned upstream commit, with a Linux x64 artifact staged by the existing build script. No binary is published or pinned for download yet; the other release targets are untouched. [linux]
- Android presents emulator video through a Flutter surface texture: the runtime writes each frame into the surface, and frame-time statistics are logged while the player runs. [android]
- A declarative build recipe and pinned upstream commit for each shippable core, with one validation and packaging driver that checks the pins before delegating the build to the existing core script. [ios, android, macos, linux, windows]
- The first eight launch cores build for windows-x64 from their pinned sources with the repository's own core driver. Each artifact links the C and C++ runtimes into the DLL, imports only Windows system libraries, and carries a stable hash so it can be pinned for download. [windows]
- A self-check mode for debug and profile builds: a named play spec runs through the native harness and writes a result that records the evidence behind each claim. A passing synthetic run is reported as a runtime check, not a game boot; release builds and targets without the harness report the check as unavailable. [ios, android, macos, linux, windows]
- An IOSurface-backed video texture bridge on iOS and macOS. One shared Swift source presents emulator frames through Flutter's texture registry, with a video channel for CPU frames and a locked-buffer entry point for hardware-rendered cores. [ios, macos]
- The player can hand frame pacing to the runtime-owned run thread on Linux and Windows, where a desktop texture bridge pulls the thread's latest frame on demand. Input goes into the loop's atomics and the display reads a two-per-second statistics stream. The thread ships off and is reached through a hidden setting, for a build being checked against it. [linux, windows]

- A native play harness that drives one core and dump from a play spec and reports frame hashes, input response, audio levels, speed, save states, battery saves, cheats and fast-forward as a JSON result. [ios, android, macos, linux, windows]
- Native audio through one shared driver on every platform: a lock-free frame ring fed by the core's audio callback, resampling with dynamic rate control, volume and mute controls, and device statistics. [ios, android, macos, linux, windows]
- A desktop video bridge that presents the runtime's latest frame as a Flutter texture on Linux and Windows. Three snapshots keep the picture stable while the core keeps running, and the player falls back to decoded frames wherever the native texture is unavailable. [linux, windows]
- A runtime-owned run thread for each session: frames paced by the audio clock, triple-buffered video, lock-free input, a control queue for pause, speed, saves and cheats, and frame-time statistics. [ios, android, macos, linux, windows]
- The play harness finds its runtime beside the executable, so it runs when staged with the runtime and a core on another device. [android, linux, macos]

### Fixed

- The play harness measures audio levels from the frame where the last scripted input is released, matching the play specification's measurement window instead of including earlier menu audio. [ios, android, macos, linux, windows]
- The play harness now reads battery RAM exposed through the legacy libretro memory API when a core registers no SAVE_RAM memory map, and rejects a zero-filled region as save evidence. [ios, android, macos, linux, windows]
- The dual-screen core build recipe now uses the live upstream repository and checks out a fixed revision, so a rebuild does not silently move to a different upstream tree. Checks now verify every build source and confirm that cores under legal hold have no build recipe. [ios, android, macos, linux, windows]
- The play harness now reports the content format it received and the formats the spec accepts when it rejects a dump, in both its diagnostic output and its result. [ios, android, macos, linux, windows]

### Release process

- Documented the release loop, the separate version schemes for the app and core sets, and who may perform each release step. A hygiene check now requires a changelog entry with every change to shipped code, and `scripts/release.sh --notes` prints the unreleased entries as draft release notes. [ios, android, macos, linux, windows]

### Documentation and release preparation

- Rewrote the core matrix as a short level reference and a one-word table with a last-verified date per row; the detailed evidence is kept by the maintainers. [ios, android, macos, linux, windows]
- Tightened the documentation test so the core matrix must keep exactly five release targets, a dated row for every core, a level ladder ending in PLAYS, and no private evidence or internal notes in the public text.
- Added a privacy policy and terms of use. The policy records that the library,
  saves, settings and tip tally stay on the device, and that the only requests
  leaving it are the store's purchase check and the optional daily update
  check in desktop downloads. The terms describe Diamond, renewal and
  cancellation, tips and the warranty terms.
- Added sections on Diamond, tips and privacy to the README, so the product
  page states the terms the app and the store listings are held to.
- Updated the licensing policy, support guide, roadmap, trademark policy and
  funding notes so they match the current product: free on every platform, an
  optional Diamond membership that supports the project and unlocks nothing,
  one-time tips, a Google Play and App Store listing in preparation, and no
  other store listing.
- Added a release workflow that builds signed and notarised macOS downloads
  when credentials are configured, Windows installers and portable archives,
  and Linux archives and AppImages. It publishes checksums and creates a draft
  release with notes taken from this changelog; nothing is published without a
  person approving it.
- Added an update checker for download builds. Settings › About can check for
  a newer release once a day, show its notes, verify the downloaded file
  against the published checksum and start the install. Store builds never
  check, and the check can be turned off.
- Release Android builds now accept signing settings from either the
  environment or a local Gradle properties file, while keeping the debug
  fallback used for test builds.

### Added

- **One host interface for every engine.** ezCORE can now launch a core through a
  selectable engine instead of only libretro, which stays the default. An original
  synthetic engine proves another engine can be driven, saved and restored through
  the same interface, with crash containment covered. Evidence: static analysis
  clean and the full test suite passed on the current main build. (#68)
- **Two more systems are playable on desktop.** SpritePocket, a 65C02 handheld,
  and PocketTick, an LCD handheld, join the downloadable cores, each built from a
  pinned upstream commit with its licence and provenance recorded. SpritePocket
  boots a generated public-domain fixture with frames, audio and a save round
  trip. Evidence: static analysis clean and the full test suite passed on the
  current main build. (#69)
- **iOS builds carry a core bundle, and every core names its source.** The release
  workflow now stages the iOS cores the manifests promise, wraps each in a signed
  framework so the App Store accepts it, and finds them at launch. The core
  catalogue, README and install guide list each core's upstream project, licence
  and download link. Evidence: static analysis clean and the full test suite
  passed on the current main build. (#83)
- **A wider set of interpreter cores ships on iOS.** mGBA, SwanStation, melonDS
  and Mupen64Plus-Next are bundled, with fixes for the upstream build breakages
  their interpreter flags exposed. Evidence: static analysis clean and the full
  test suite passed on the current main build. (#85)
- **Every licence-compatible core is bundled on iOS.** The remaining interpreter
  builds are wired up with per-core SDK fixes, and all licence-compatible cores
  are declared as bundled in the iOS delivery tier. Evidence: static analysis
  clean and the full test suite passed on the current main build. (#87)
- **Search from the Library.** Press `/`, a letter or a digit to open a full-screen
  search field with that text already entered; results filter by title or system,
  and Escape returns focus to where it was. A wide screen shows an on-screen key
  grid and recently played games, while a phone uses the system keyboard and
  suggests systems when nothing matches. Evidence: static analysis clean and the
  full test suite passed on the current main build. (#90)
- **Clear states for empty, loading and failed launches.** The Library explains
  when it has no games and offers to add some or open Systems; a missing BIOS
  file opens a sheet naming the file and offering core details; a crash offers a
  snapshot resume or a return to the Library; and a search with no results
  suggests systems. Evidence: static analysis clean and the full test suite
  passed on the current main build. (#95)
- **A PlayStation 2 that boots without a BIOS.** DualVU is a second PS2 core built from
  Play! (BSD-2-Clause) and its built-in HLE kernel. It boots PS2 ELFs with no firmware file
  present; LRPS2 remains the accuracy option when you supply your own dump. Linux x64 is
  verified rendering PS2 homebrew (640×448, save-state round trip). The build carries three
  local BSD-2-compatible fixes (libretro teardown, IPU PACK guard, save-state hex parsing).
- **BIOS-free audit.** `docs/BIOS_FREE.md` records, per BIOS-using core, whether an open/HLE
  path exists, how to enable it, its licence, and what still needs a real dump. DS now boots
  on melonDS FreeBIOS with no firmware at all; the Sega CD/SMS/GG BIOS filenames in the
  BlastProc manifest were corrected.
- **Cores bring their own data files.** A core package can now ship the data
  its emulator needs in the system folder — Dolphin's `Sys` folder for
  GameCube, PPSSPP's assets for PSP — and ezCORE puts it in place before the
  game starts, refreshing it when the core updates. It is checked to be data
  only and never includes BIOS, firmware or keys; a folder you made yourself
  is never touched. (ADR-021, proposed.)
- **ezCORE looks like the OS it is.** One top bar on every space carries the
  ezCORE lockup and a status corner that only shows what is true: the time,
  and P1 while a controller is connected. The
  rail holds four spaces — Library, Systems, Capsule (every save, now one tap
  away instead of inside Settings) and Settings — switched with keys 1–4; Esc
  goes back. The library opens on "Library": system tabs, a sort menu,
  and a 3D shelf with flatter angles, floor reflections and a glowing front
  cover over the game's art. Its dock shows the system, file type and size,
  with a favourite heart, Let's play (or Resume) and a menu (game page, play
  from start). On desktop, key hints show how to browse.
- **The ezCORE brand, everywhere.** The twin-hexagon mark, the "ez CORE"
  wordmark, the app icon and its dark, light and blue variations are now exact
  vector files generated from one source (`scripts/build_brand.py`), with
  sharp launcher icons on Android, iOS, macOS, Windows and — new — Linux. The
  app draws the same mark in its sidebar and the full lockup in About, and the
  window is titled ezCORE. See `docs/BRAND.md`.
- **3D, Grid or List — your choice, in Library and Cores.** The 3D shelf is
  back: the game in front faces you, its art fills the background, and one bar
  carries its action — Resume if you have played it, otherwise Play. It opens
  on the game you played last. Browse by swiping, the mouse wheel, the arrow
  keys or a controller's d-pad; open the front game for its page. Grid and List
  keep Resume and Continue playing on top. Cores get the same three views, and
  on wide screens the details follow the core in front. Each choice is
  remembered.
- **Sticks, keyboard, mouse and touch reach your games.** Controller sticks
  are real analog input (Linux and Windows today). Every key reaches games that
  read a keyboard; in DOS and adventure games the keyboard is all theirs and
  **F12** opens the menu. The mouse moves and clicks in games that use one, and
  touching the game picture is a touchscreen — the DS lower screen works.
- **The engine understands more than buttons.** Cores can now read analog
  sticks (and pressure triggers), a mouse, a keyboard (including the key events
  DOS and computer cores rely on) and a touchscreen pointer (the DS bottom
  screen) — through both the normal and the crash-protected way of running a
  core. Hooking these up to your controllers, keyboard, mouse and touch is the
  next step.
- **A real page for every game.** Its own art fills the background; Resume
  (or Play) is the big action, with Play from start beside it. Every save is a
  card with a readable name — Automatic, Quick save, Saved 14:22 — that you can
  load or delete. Choose the core, manage cheats, see the file, favourite it or
  remove it from your library (the file itself is never deleted).
- **See where you are.** Games and cores lift on hover, and keyboard or
  controller focus shows a bright ring. The Resume card shows the game's art,
  and moving between Library, Cores and Settings fades instead of cutting.
- **Cores can ship their own controls.** A core package may include on-screen
  layouts (and device shells) for its systems; they are checked as strictly as
  everything else in a package and used for that core's games. Your own edited
  layout still wins, and Reset returns to the core's design.
- **Settings in plain words.** One "Settings" heading instead of slogans and a
  "local preferences" badge; every section titled for what it is; jargon
  ("frames stepped per tick", "emulated PCM", "native sink") replaced with
  what it means for you. "Time capsule" is now simply Saves.
- **A clear Cores screen.** Cores are listed by the systems they play, each
  with a plain status (Ready, needs BIOS files, Download to install, Not
  available on this device) and a Verified/Unverified label. Details and
  actions sit beside the list on wide screens and open as a page on phones;
  "Install core from file" is a labelled button. Show games opens the library
  filtered to that system. Fixes the phone overflow on the old screen.
- **Saved core settings are applied when a game starts.** Per-core and per-game
  option overrides are stored, resolved (a per-game value wins over a per-core
  value), and handed to the core after it loads but before the game does,
  because many cores read their options only while loading a game. A setting
  the core no longer declares is reported, not fatal. There is no settings
  screen for core options yet; this is the plumbing it will use.
- **Cores can ship recommended settings.** A core manifest may declare
  `default_options`: starting values for the core's own settings, validated as
  plain strings and always overridden by your own choices. The N64 core uses it
  to start on its software renderer, which is the only way it can draw until
  GPU support lands.
- **Crash protection (experimental, off by default).** Settings > Emulation >
  Crash protection runs each game's core in a separate helper process
  (`ezcore_core_host`). If the core crashes or stops responding, only that game
  ends, with a plain message; the app, your library and your saves are
  untouched. Linux verified; Windows packaged but not yet run; macOS and Android
  not wired yet; iOS cannot support it (Apple forbids helper processes).
### Changed

- The Android NDK, Flutter, Dart and host compiler versions are now pinned in one place for every build, so CI and local cores are compiled with the same toolchain. [ios, android, macos, linux, windows]
- **One app name on macOS and Windows.** The macOS and Windows build settings, the packaged app paths and the macOS install instructions now use ezCORE. Evidence: `flutter analyze` reported no issues and the full `flutter test` suite passed (1131 passed, 66 skipped).
- **Player and pause screens match the design.** The pause menu uses plain snapshot
  labels on phones and the controls icon for its Controls action, the game preview
  recedes with the measured margin and shadow, and the on-screen controls sit at
  the specified positions on desktop, phone portrait and phone landscape. Evidence:
  static analysis clean and the full test suite passed on the current main build. (#79)
- **The approved screens ship, and bundled cores install on iOS.** The Library,
  game detail, Capsule and player screens carry the agreed designs. ezCORE also
  hashes a bundled core's signed framework at startup so it installs after the
  store re-signs it; downloaded and user-supplied cores keep their published
  hashes. Evidence: static analysis clean and the full test suite passed on the
  current main build. (#84)
- **The Library looks match the design.** The shelf, wall, grid and list views
  follow the specified cover order and badges, the list reads Last week for recent
  saves, and the phone look picker shows five rows. Evidence: static analysis
  clean and the full test suite passed on the current main build. (#86)
- **Phone controls match the design.** Portrait and landscape layouts keep the
  centred Menu pill, shoulders, D-pad, face buttons and system-key row at the
  measured positions. The layout editor labels its selected face group at the
  design's light colour and draws a clean accent outline, and saved layouts keep
  their positions. Evidence: static analysis clean and the full test suite passed
  on the current main build. (#92)
- **TV, handheld and ultrawide layouts match the design.** TV shows a centred cover
  fan and a full-width detail bar, handheld reduces the rail to icons and keeps
  pad hints visible, and ultrawide widens the fan and caps the detail bar. The
  layouts are derived from the existing layout and input state. Evidence: static
  analysis clean and the full test suite passed on the current main build. (#94)
- **Accessibility and feedback settings take effect everywhere.** Chosen text size
  reflows every screen, reduce-motion applies app-wide, Follow system can be
  selected again after the switch changes, and interface sounds and controller
  rumble are generated at runtime from the shared input hooks. Sounds stay silent
  while a game runs. Evidence: static analysis clean and the full test suite passed
  on the current main build. (#97)
- **Hardware artwork comes from the project's vector designs.** Nineteen
  system-family images were rendered from their design SVGs in a browser engine
  and saved as transparent 1024×683 WebP files under the names the app already
  uses; the unknown-system fallback is unchanged. Evidence: static analysis clean
  and the full test suite passed, with each file compared pixel by pixel against
  its render.
- **Library and Capsule use plain titles.** Both screens now show just their names,
  with no eyebrow above either one, and a played game's dock no longer ends its
  last-played line with a tagline. Evidence: static analysis clean and the full
  test suite passed on the current main build. (#82)
- **A simpler home.** Three destinations — Library, Cores, Settings — on every
  screen size. Library opens on **Resume**: one tap back into the game you
  played last, from where you left off, whatever system it is. Below it,
  Continue playing, filters named by system (never by core), and every game.
  Removed: the decorative clock/Wi-Fi/"P1" bar, slogans, the duplicate system
  menu, and the cover-flow carousel and its settings. Saves live with each game
  and in Settings.
- **Real on-screen controls.** Each system family gets a proper layout in
  portrait and landscape — d-pad, face buttons in the system's own style
  (Nintendo letters, PlayStation symbols, Genesis A/B/C), shoulders and
  Start/Select — and handhelds get a device shell; the Nintendo DS shows its
  two screens as a clamshell with a hinge, side by side in landscape.
  Multi-touch, slide between buttons, diagonals on the d-pad. On by default on
  phones and tablets, off on desktop; toggle from the pause menu.
- **Make the controls yours.** Pause menu → Edit controls: drag any button,
  resize it, hide the ones you never use (Menu always stays), set opacity, save
  — per system and orientation — or reset to default.
- **Controllers, properly.** Remap any button in Settings > Controllers
  (press the button you want; reset to default any time). Hold **Select +
  Start** in a game for the pause menu. A controller now drives every menu:
  d-pad moves, A chooses, B goes back.

### Fixed

- **iOS builds embed cores again.** A Library design change had dropped the Xcode
  build phase, the framework lookup and the runtime pin override, leaving new
  builds without cores; all bundled cores are installable again. Evidence: static
  analysis clean and the full test suite passed on the current main build. (#88)
- **The iOS core bundle phase no longer fails with many cores.** A count command
  closed its pipe early once more than forty core files were staged, which failed
  the Xcode step under strict shell error handling; the phase now reports the
  wrapped core count directly. Evidence: static analysis clean and the full test
  suite passed on the current main build. (#89)
- **Three CMake cores build for iOS.** Flycast, Play! and Dolphin were configured
  with the host SDK and produced libraries the App Store rejects; they now use the
  iOS SDK with the right platform and graphics flags. Evidence: static analysis
  clean and the full test suite passed on the current main build. (#91)
- **The iOS core bundle passes App Store validation.** Build scripts are excluded
  from core system data and executable bits are cleared, so the store no longer
  treats them as unsigned code. Evidence: static analysis clean and the full test
  suite passed on the current main build. (#93)
- **Only one item is focused at a time.** The Library, game detail and Settings
  now share a focus owner, so a pointer, the arrow keys and the D-pad no longer
  highlight two elements at once. Focus is remembered per screen and restored on
  return, and the cover shelf nudges at the end of a row. Evidence: static analysis
  clean and the full test suite passed on the current main build. (#96)
- **The app now names itself ezCORE and ships cleanly to TestFlight.** The home-screen
  label on Android and iOS reads ezCORE, and the iOS app declares that it uses only
  exempt encryption, so an internal build no longer waits for a manual export-compliance
  answer. Checked in the change: the manifest label, the iOS display name and the
  `ITSAppUsesNonExemptEncryption` key. (#75)
- **The test suite passes on main.** Seven cases that failed on a clean checkout now pass.
  Fixtures that assumed a Linux host use the current platform key, the host library suffix
  and a genuinely foreign platform key; the extension sweep covers the two disc formats
  declared by DualVU; the runtime case uses the build that setup provides; DualVU resolves
  to the existing PS2-family artwork; and the two host toolchain checks skip with a named
  reason only where the tool is absent. Nothing was deleted or weakened. Evidence: static
  analysis clean and the full suite passed, with only the pre-existing named skips. (#77)

- **PSP games draw, and quitting them no longer crashes.** Cores that declare
  their settings the way most libretro cores do (`SET_CORE_OPTIONS_V2_INTL`)
  had every setting silently dropped; PPSSPP then never presented a frame. It
  now renders. ezCORE also now tells a core its graphics are going away before
  it unloads the game, as RetroArch does — PPSSPP crashed on quit otherwise.
- **Dreamcast games draw on the GPU.** Flycast crashed as soon as a game
  started, because ezCORE answered the core's "which graphics API do you
  prefer?" question wrongly and then accepted Vulkan, which it cannot display
  yet. It now prefers OpenGL and says no to Vulkan, so Flycast renders on
  OpenGL.
- **Covers no longer reload on every frame.** Each cover dropped its image
  from memory whenever it was redrawn, so a scrolling shelf re-read every
  cover from disk 60 times a second. A cover is now reloaded only when its
  file is replaced.

- **Cores now get to finish closing a game.** The runtime never called a core's
  `retro_unload_game`, where many cores write battery saves and caches; it is
  now called, and shutdown follows libretro's order (unload the game, release
  GPU resources while the context still exists, then shut the core down).
- **N64 runs on its GPU renderer.** A request for a desktop OpenGL "core
  profile" context got a mobile (GLES) one, the core was never told its context
  was ready, its framebuffer was a fixed 64×64, and a libretro call was handled
  backwards (writing into the core's memory). With those fixed, Mupen64Plus-Next
  renders with GLideN64 on Linux. PSP, Dreamcast and GameCube still need work.
- **A core that draws with OpenGL no longer crashes the app on its first
  frame.** The runtime read the "frame is in the GPU" signal as a pixel address;
  it now reads the frame back from the GPU (right way up) so it shows like any
  other. Real GPU cores (N64's GLideN64, PSP, Dreamcast, GameCube) still need
  further work before they render; see `docs/MATRIX.md`.
- About showed version 0.1.0 in a 0.2.0 build. The version now comes from one
  place, with a test that fails if it drifts from the build.
- After leaving a game, Settings stopped hearing controller events on Android
  and iOS: each screen made its own controller service, and closing the
  player's cleared the channel for everyone. There is now one shared service.
- **A real pause menu.** Resume, save and load state, cheats, show/hide
  controls, fast-forward, screenshot, reset and quit — from the Menu button,
  Esc, or the system Back gesture (which no longer drops you out of a game).

### Fixed

- **Core settings now reach the core.** The runtime stored the options a core
  declared and let the host change them, but never answered the two requests a
  core uses to read them (`GET_VARIABLE`, `GET_VARIABLE_UPDATE`), so every core
  silently ran on its built-in defaults. Covered by a new `core_variables`
  native test that checks the value from the core's side, not the runtime's.
- **Held input can no longer latch.** Pressing reset no longer leaves a button
  held down, loading a game no longer carries held buttons across the boundary,
  and unplugging a controller mid-press no longer leaves that direction stuck for
  the rest of the session — on Windows and on Linux.
- **The second player's controller now reaches port 1.** The input path
  hardcoded port 0, so no controller could address a second port. It now carries
  the port, defaults to 0 so existing behaviour is unchanged, and pausing
  releases every port.
- **Stick and trigger calibration.** The Windows deadzone swallowed more than a
  third of full stick deflection, and analog triggers registered as pressed at
  30 of 255 — so a trigger resting from ordinary drift read as fully pulled. Both
  are now proportionate to full scale. On Linux, stick range is read from the
  kernel's real axis range (`EVIOCGABS`) instead of being seeded from whatever
  the stick happened to report first, which could permanently latch a direction
  after a single spike at connect.
- **A control held across a pause or app switch now re-sends on resume.** The
  host releases held buttons when paused, but the input poller only emits on
  transitions, so a still-held control went silent until it was released and
  re-pressed. The poller now re-syncs with the host.
- **Linux mouse movement is no longer discarded.** Relative-axis (`EV_REL`)
  events were read and thrown away, so no mouse or trackball could ever reach a
  core. They are now decoded and surfaced.

### Added

- The crash-containment spike's exit-code contract now has automated coverage: a
  test core that faults on demand proves that a real segmentation fault is
  classified as a crash. This validates the contract only — **the app still
  terminates with a crashing core**, and process isolation is not implemented.

### Changed

- **The RENDERS verification level now proves save/restore fidelity.** The boot
  harness previously printed the post-restore pixel sum without checking it, so a
  core whose restore corrupted the framebuffer still counted as verified. The
  sum is now compared against the pre-restore value within a documented 2%
  tolerance, and a lossy restore fails. This is a loose smoke gate, not
  pixel-exactness: a core swapping two equally-weighted sprites can still pass.
  Existing verification levels are unchanged; the maintainer should re-run the
  boot matrix to confirm no cell regressed.
- Corrected the documented kernel capability count, which had gone stale in six
  files. The kernel answers 13 of the 93 environment commands the vendored
  libretro header defines, not the 7 of 92 previously claimed. The counting
  command is now printed in the documentation so the figure can be recomputed
  rather than trusted.
- Documented the verification levels against what the harness actually asserts,
  and recorded per-file licence provenance for the local test fixtures: one of
  the three is CC0, one is a third-party copyrighted suite, and one has no
  declared licence.

### Changed

- Reworked desktop and phone Library browsing into a responsive cover-flow
  experience with nearby covers, centered paging, and Classic, Gentle, and Flat
  motion styles. Tablet layouts keep the focused Continue/Recently added hub.
- Replaced the Systems catalog vector drawings with consistent, project-generated
  product renders. Added system-family artwork fallbacks for future cores and
  improved the core browser across portrait, landscape, and compact layouts.
- Hardened pinned screenshot covers so replacing bytes at an existing path
  evicts stale Flutter image-cache state and remounts the cover with the new
  revision.

### Fixed

- Cores that do not export the optional libretro `retro_cheat_reset` or
  `retro_cheat_set` symbols now load normally; unsupported cheat calls fail
  safely instead of being treated as a core-load error.
- **Orbit design evidence can no longer drift or regress silently.**
  `design/ezcore-orbit/verify_brand.py` captured the `details` and `pause`
  screens with no settle wait, so those screenshots raced the overlay's `.3s`
  fade-in and could commit a semi-transparent overlay with the library legible
  through it. Capture is now deterministic — `reduced_motion='reduce'` (which
  the prototype already honours), pinned Chromium colour/raster flags, and an
  explicit wait for every animation to finish before each screenshot, and
  every capture passes Playwright's `animations='disabled'`, which
  fast-forwards transitions that start after the wait — a transition tail was
  flipping `responsive-768.png` between two byte states across runs. The run
  also asserts the overlay still has a working `backdrop-filter` and a scrim
  opaque enough to obscure content without it, and now records each state's
  `height`/`scrollHeight`, which it previously never captured.

### Added

- **`scripts/check_design_evidence.py`** — dependency-free (standard library
  only) gate over the committed evidence, wired into the pre-commit hook. It
  fails when a capture is missing, blank, implausibly sized, from a different
  run than the rest, out of step with `report.json`, when `report.json` records
  fewer than the expected 36 states, or when the overlay backdrop check is
  absent. It runs only when a commit actually touches the evidence directory.
  Escape hatch: `EZCORE_SKIP_DESIGN_EVIDENCE=1`.

  This is the blind spot that let 18 committed PNGs change height (android
  +4px, ios +4px, windows +21px) while `report.json` stayed byte-identical:
  height was never recorded, so nothing could cross-check the files. The report
  now records each capture's own `captureWidth`/`captureHeight`, read back from
  the PNG header, which is what makes the cross-check possible at all.

  Determinism is demonstrated rather than asserted: two back-to-back runs
  produce 57 of 57 byte-identical PNGs with zero differing pixels. The two
  sources of real pixel drift were a live clock in the shell header and a toast
  that self-hides on a 3s timer; neither is a CSS animation, so waiting on
  `getAnimations()` never saw them. The clock is frozen for the run and
  transient toasts are dismissed before each capture.

### Verification

- Current main build re-checked for this changelog: `flutter analyze` reported no
  issues and the full `flutter test` run passed with no failures. Every line above
  was checked on that build. On-device and simulator review of the changed screens
  is outstanding before the next upload.
- Replacement-stack checks: `flutter analyze` clean; `flutter test --no-pub`
  **441 passed / 15 skipped / 0 failed**; Linux CTest **3/3**; Linux debug and
  Android debug builds passed.
- Manifest, license, artwork provenance/WebP decode, banned-content, and
  whitespace gates passed. Device boot and unlisted platform execution remain
  unverified.

## [0.2.0] — 2026-09-23

**Hybrid on-demand cores, ROM import hardening, license-wording scrub.**

### Added

- **On-demand core downloads (hybrid delivery — ADR-013).** The three
  desktop giants — `pointclick` (~170 MB staged), `dreamarc` (~39 MB),
  `powercube` (~27 MB) — are now `delivery: download` on desktop instead
  of living inside the package. The Core Manager fetches them from this
  repository's GitHub Releases (`cores/release.json` = repo + tag + asset
  names, generated by `build_catalog.py`), streams them to a `.part`
  file, verifies every byte against the manifest's sha256 pin, and only
  then stages + registers them. All other cores stay `bundled`; iOS never
  downloads (App Review 2.5.2/4.7) and Android keeps its bundled tier.
- **Per-core ROM validation** — playable extensions come from the real
  manifests; system files with the same or similar extensions are
  rejected before import (`rom_validation_deep_test`, driven from the
  committed catalog).
- **"ezCORE ROMs" folder dialogue** — the app asks before creating its
  managed ROMs folder on device.

### Changed

- **License-wording scrub (repo-wide)** — "legal"-type phrasing replaced
  with license/compliance wording; the `legal_audit` gate was renamed
  `license_audit`.
- **`license_audit` treats `download` as distribution** — the
  non-commercial and GPL-2.0-only bans, notices rule, and pin rule cover
  on-demand cores exactly like bundled ones (gate gap this feature would
  otherwise have opened).
- **`fill_manifest_data.py --check` runs in the pre-commit hook** next to
  `banned_content_scan` and `license_audit` — manifest/policy drift
  cannot be committed.
- Fresh core re-pins for `pointclick`/`portcomp`/`powercube` on the
  current host toolchain (GLIBC_2.43), clearing the 7 stale-artifact test
  failures; `gambatte` removed from all ship tiers (GPL-2.0-only cannot
  combine with this GPL-3.0-only app).

### Verification

- `flutter analyze` clean; `flutter test` **354 passed / 15 skipped /
  0 failed** (14 new hybrid-download tests, written failing-first);
  `fill_manifest_data --check`, `license_audit`, `pin_artifacts --check`,
  `banned_content_scan` green.
- Hybrid path proven by unit tests: URL construction, verify-or-discard
  on hash mismatch, no partial files after transport failure, staging
  keeps verified downloads, iOS refusal.
- **Not verified on this host:** macOS/Windows/iOS builds — not built
  here, not claimed.

[0.2.0]: https://github.com/0xJ1nn/ezcore/releases/tag/v0.2.0

## [0.1.1] — 2026-09-19

**Rebuilt without the non-commercial cores** (license audit applied).

### Removed

- **FinalBurn Neo, Snes9x, Genesis Plus GX** — removed from all binary
  distributions (non-commercial licenses). They remain in-tree as build
  recipes only. v0.1.0 was a free distribution under those licenses'
  free-use terms and is unaffected.

### Fixed

- `fill_manifest_data.py` now treats `snes9x` + `genesis_plus_gx` the same
  as `fbneo` (absent from all OS delivery maps) — the script previously
  expected `bundled` because they were still in the tier lists, causing
  manifest drift.
- Stale NC core dylibs left in `build/macos/.../cores/` from v0.1.0 were
  not cleaned by `release.sh` (it only adds, never removes). Manually
  removed; future `release.sh` runs should `rm -rf` the cores dir before
  staging.

### Verification

- macOS arm64: 15 cores bundled, ad-hoc signed + sandboxed, app launches
  to Library empty-state. SHA256SUMS verified by re-download.
- Android arm64: 8 cores bundled, arm64-v8a only. SHA256SUMS verified.

[0.1.1]: https://github.com/0xJ1nn/ezcore/releases/tag/v0.1.1

## [0.1.0] — 2026-09-19 (original public release)

### Removed (from the codebase, not the release)

- **Snes9x and Genesis Plus GX are no longer distributed in any binary.**
  Their upstream licenses are non-commercial and ezCORE ships one artifact
  for everyone (free or paid), so they stay in-tree as build recipes only —
  compile your own if you want them. v0.1.0, already published, was a free
  distribution under those licenses' free-use terms and is unaffected.
- `roms/` — a stray commit had added failed Internet Archive downloads of
  commercial games under their commercial filenames (plus copies of the two
  homebrew fixtures, which already live in the gitignored `native/test-roms/`).
  `roms/` is now gitignored.

### Added

- `scripts/license_audit.py` — machine check for the licensing rules
  (non-commercial cores never bundled, holds stay empty, bundled cores are
  attributed and pinned). Wired into `scripts/release.sh` and the new
  pre-commit hook.
- `.githooks/pre-commit` + `scripts/install-hooks.sh` — commits are blocked
  when the banned-content scan or the license audit fails.

## [0.1.0] — 2026-09-19

**First public release.** Early build — expect rough edges; see the notice
at the top of [`README.md`](README.md).

### Added

- **Orbit console UI** — Library (CoverFlow + game dock, grid view, search,
  keyboard browse), Systems (core browser with add/remove and per-core
  license info), Time Capsule (local save-snapshot vault with
  resume-and-load), Player (pause, quick-save, fast-forward, screenshot →
  cover, touch pad + haptics, live cheats, slot save/load, reset, "Take a
  breather" autosave overlay), Settings (six local-preference tabs).
- **ezCore Runtime (C11, ABI v1)** — session lifecycle, frame loop, AV
  buffers, input, save states, SRAM handoff, cheats; POSIX/Win32 dynload
  seam with sha256 verification before load; `fork()`-isolated native boot
  tests with a synthetic core (no ROMs needed).
- **Modular core system** — 18 built libretro cores with per-core
  manifests (license, pins, execution policy, BIOS policy); merged
  `cores/catalog.json` asset; sha256 pins verified at staging and release.
- **Platform builds** — macOS arm64 (app + 18 cores built, 17 bundled);
  Android arm64 (APK, release keystore signing); Windows/Linux shells in the
  CI matrix (no binaries yet).
- **Docs** — INSTALL, BUILDING, ARCHITECTURE (as-built), CORE_SYSTEM,
  MATRIX, RELEASE_PLAN, RELEASING, THIRD_PARTY_NOTICES, TRADEMARKS, DMCA,
  SECURITY, SUPPORT, CONTRIBUTING.
- **Repo infrastructure** — CI workflow (5-OS matrix), full-matrix workflow,
  release workflow with checksums + notes files, issue/PR templates,
  CODEOWNERS, dependabot.

### Fixed

- BIOS presence gate could never match files for cores whose manifest
  entries carried annotations (`beetle_pce`, `beetle_saturn`, `melonds`,
  `flycast`, `fbneo`) — the player's boot gate always reported "BIOS
  missing". Entries are now bare filenames (notes moved to `bios_notes`),
  with defensive normalization at parse time; blanket boot gates on
  CD/NeoGeo-only firmware were relaxed to warnings for HuCard/arcade
  titles.
- `release.sh` copied every staged core into every bundle, contradicting
  FBNeo's own "held pending review" policy; releases now bundle exactly the
  cores whose manifest `delivery` promises `bundled` for the target OS.
- Analyzer: unused SHA-256 field removed; harness print lints scoped so
  `flutter analyze` is clean project-wide.

### Known limitations (0.1.0)

- macOS arm64 is the only platform with a locally built, run-verified app;
  ad-hoc signed (not notarized).
- Android: builds + installs; on-device boot verification pending a device
  lab.
- Windows/Linux: no binaries yet — build from source for now.
- iOS: not distributed (no Apple identity yet).
- Core verification: 3 cores boot-and-render verified (SameBoy, Gambatte,
  mGBA); the rest load and identify — render verification in progress.
- FBNeo held from shipping (compatibility review).
- macOS sandbox: typed-path import of arbitrary folders stays limited to
  what the system picker / security-scoped bookmarks allow.

[0.1.0]: https://github.com/0xJ1nn/ezcore/releases/tag/v0.1.0
