# Privacy

**Last updated: 24 December 2026**

ezCORE runs on your device. There is no account, no server and no data
collection. This page describes the small amount of information the app keeps
locally and the cases where a request leaves the device.

## What is stored on your device

Everything ezCORE keeps lives in the app's own folder on the device you use.
Nothing is uploaded.

If you choose a saves folder in Settings, ezCORE also puts your saves there,
with a list of them that names the kind of device, such as "Windows". When that
folder belongs to a service such as iCloud Drive or Dropbox, that service
carries it to your other devices under its own privacy policy. ezCORE itself
sends nothing, and no folder is used until you choose one.

- **Library index** — the games you add, their location, the core you chose for
  each one, your favourites and how you like the library sorted.
- **Saves** — save states and battery-save data, kept with the games they
  belong to.
- **Settings** — appearance, controls, audio and the other local preferences
  described in Settings.
- **Support** — whether you made the Supporter purchase, and a count of the
  tips you have sent, so the app can thank you. Both stay on this device.

You can remove any of this by clearing the app's data or deleting its folder.

## What leaves the device

Ordinarily, nothing. There are four exceptions:

- **Store purchases.** In the App Store and Google Play builds, the
  Supporter purchase or a tip is checked by Apple or Google on the device. ezCORE
  only reads the result of that check to know what you have bought. The store
  handles the payment and your purchase details; ezCORE never receives them.
- **Update check on desktop download builds.** The Windows, Linux and macOS
  download builds make one request a day to the GitHub Releases API to see
  whether a newer version has been published. The request contains no
  information about you, your library or your saves. You can turn it off in
  Settings › About under "Check for updates automatically". Store builds never
  make this request.
- **Titles and covers, when you turn them on.** "Look up titles and covers" in
  Settings downloads the libretro project's public lists of games from GitHub,
  one for each system you have games for. ezCORE finds your games in them on
  your device. It then asks the same project's cover collection on GitHub for
  each game it found, by the game's official name. Your files, their names and
  their checksums are never sent. Lists and covers stay on your device, and
  while the setting is off nothing is requested. GitHub sees your internet
  address, as with any download.
- **Core downloads, when you ask for them.** Downloading a core fetches that
  core's file from the project's GitHub releases. Nothing about your library,
  files or saves is sent.

Android and macOS release builds carry the network permission these requests
need; nothing is sent except the requests above.

## What ezCORE does not do

- No analytics or usage measurement.
- No crash reporting.
- No advertising, advertising identifiers or tracking.
- No account, sign-in or profile.
- No collection of personal information, and no sale or sharing of it.

## Children

ezCORE does not collect data from anyone, including children. There is no
account to create and no information to submit.

## Contact

Questions about this policy belong on the project's GitHub issues page. See
[`SUPPORT.md`](../SUPPORT.md) for the other ways to reach the project.
