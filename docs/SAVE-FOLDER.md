# Your saves in a folder of yours

ezCORE keeps battery saves and snapshots on the device you play on. In
Settings › Storage you can also choose a folder for them. When a program such
as iCloud Drive, Google Drive, Dropbox, OneDrive, Syncthing or Nextcloud keeps
that folder the same on several devices, you can stop on one and go on on
another. The saves also outlive the app: delete it, install it again, choose
the same folder and add your games, and the saves are back.

ezCORE sends nothing itself. It reads and writes the folder; the program that
owns the folder does the rest.

## Which folder

| Device | What to choose |
| --- | --- |
| iPhone, iPad, Mac | A folder in iCloud Drive, or in another app that offers folders in Files |
| Windows, Linux | A folder that your sync program keeps, or any other folder |
| Android | A folder on the device that a sync app keeps, or in an app that offers folders in the system's folder picker |

The Google Drive app on Android does not offer its folders to other apps. Use
an app that keeps a folder on the phone in sync.

Choose the same folder on every device. ezCORE makes a folder called
`ezCORE saves` in it.

## When it happens

When the app opens or comes back to the front, before a game starts, when you
leave a game, and when you switch to another app during one. "Sync saves now" in
Settings does it at once.

A game is recognised by its contents, so the file may have another name on each
device. A zipped and an unzipped copy count as one game. Snapshots go to
devices where the game uses the same core, because a snapshot fits only the
core that made it. Pins stay on the device where you set them.

## What protects your saves

- **Two saves are never mixed up by their time.** Each save carries a count of
  the changes made on each device. ezCORE replaces a save only with one that
  was made from it.
- **Played on two devices before they could sync?** ezCORE asks which save you
  want before the game starts. Nothing is replaced until you answer. Two
  different snapshots of one name both stay; one gets the device's name.
- **A file that has not arrived completely is not used.** Each save is stored
  under the checksum of its contents and is checked before it is taken over. A
  battery save and the automatic snapshot that belongs to it change together.
- **What is replaced is kept.** For two months, a battery save that another
  one replaced can be brought back on the game's page, under Earlier saves.
- **A running game is left alone.** Its saves change only after you leave it.

An empty or unreachable folder never deletes anything on the device.

## What is in the folder

```
ezCORE saves/
  devices/<id>.json      which version of each save a device has
  <game>/<checksum>.save  the saves
```

Each device writes only its own list, so two devices never write one file. A
save that no device uses any more is deleted by the device that put it there.
If you empty the folder, the devices fill it again.
