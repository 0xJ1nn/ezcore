# Native content access

> **Version:** 1.0
> **Date:** 2026-12-20

A disc image is gigabytes, so the app must never need the whole file in
memory. Two seams decide how content reaches a core, and both are keyed on
one fact: whether the core reads the file itself.

---

## 1. `need_fullpath` — the core reads the file

A libretro core reports `need_fullpath` in `retro_get_system_info`. When it
is true the core opens the path itself and `data` may be null: the runtime
passes the path through to `retro_load_game` and nothing is read into the
app.

## 2. Byte cores — the file is mapped, not read

A core that wants the content in memory is handed a view of a private,
copy-on-write mapping of the file (`ezcore_load_game_from_file`, backed by
`runtime/src/ezcore_content_map.c`). The operating system pages the file in
as the core touches it and can drop clean pages under pressure, so resident
memory follows what the core reads, not the file size. The mapping is
writable for the core: a core that patches or byte-swaps content in place
writes into this process's private pages and the file on disk is unchanged.

The mapping is released when the session is unloaded, since a core may keep
pointers into content for the whole session.

The whole-file read this replaces (`File.readAsBytes`) allocated the entire
image: loading a 4 GiB image grew the process by 4 GiB. With the mapping the
same image peaks at a few dozen MiB.

## 3. Limits

Content size is limited per format by `RomValidator.maxContentBytes`:
disc and container formats may reach 8 GiB, cartridges and descriptors
keep 512 MiB. A file over its limit is refused at import with a message
naming the limit. Files above the copy cap stay where they are instead of
being copied into the managed ROMs folder.

---

## Platform notes

| Target | How content is opened | Large files |
|---|---|---|
| Linux x64 | Path from the picker, mapped for byte cores | Works: `mmap` is the same call |
| Windows x64 | Path from the picker, mapped for byte cores | Works: `CreateFileMapping`/`MapViewOfFile` |
| macOS arm64 | Security-scoped bookmark held during load, then mapped | Works while access is held; the mapping is created inside `withAccess` |
| Android arm64 | Path in app-accessible storage, mapped | Works for files the app can open by path |
| iOS arm64 | Path inside the app sandbox or a picked document, mapped | Works for files the app can open by path |

Android `content://` URIs and iOS document-provider items are not opened
directly: the file picker hands back paths the app can read, and this
document describes what the shared code does with them. Reading a URI that
is not a path would need its own platform channel, which does not exist
yet.

---

## Tests

```
test/large_disc_import_test.dart        — a sparse 4 GiB image imports; hashing stays bounded
test/emulation_service_test.dart        — large unmappable content is refused, not read whole
runtime/test/test_content_map.c         — a sparse 4 GiB image loads mapped; peak RSS bounded
```
