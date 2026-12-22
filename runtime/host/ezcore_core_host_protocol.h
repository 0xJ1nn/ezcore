// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* ezcore_core_host_protocol.h — the wire contract between ezCORE and
 * ezcore_core_host, the helper process that runs one core session (P6,
 * crash containment).
 *
 * This is NOT a core ABI. Cores still speak libretro and know nothing about
 * it; this is how the *app* talks to the process that hosts a core, so a
 * crash in the core kills that process instead of the app.
 *
 * Framing, both directions, all integers little-endian:
 *
 *   u32 length   bytes that follow (never 0)
 *   ...          `length` bytes of body
 *
 * Request body:  u8 op, then the op's arguments.
 * Response body: u8 status (EZH_OK / EZH_ERROR), then the op's results;
 *                on EZH_ERROR the rest is a UTF-8 message (no length prefix).
 *
 * Strings are u32 byte length + UTF-8 bytes (no terminator). Byte blobs are
 * u32 length + bytes.
 *
 * Ops (arguments -> results on EZH_OK):
 *   OPEN       str core, str content, str system_dir, str save_dir,
 *              u32 n, n x (str key, str value),
 *              u32 c, c x (str dir, str file, str to)
 *              -> str core_name, u32 w, u32 h, f64 fps, f64 sample_rate,
 *                 u32 n_rejected, n_rejected x str key, u8 can_save
 *
 * `can_save` is 1 when the loaded core can serialize a save state right now,
 * 0 when it cannot (its `retro_serialize_size()` is 0, as the LCD-handheld
 * core does). The app uses it to hide the snapshot affordance instead of
 * offering a button that can only fail. It is the last field of the reply on
 * purpose: a reader that stops early still parses everything before it.
 *   FRAME      u32 count (1..8)
 *              -> u8 has_frame; if 1: u32 w, u32 h, blob rgba, blob pcm
 *                 (pcm is s16 stereo; empty when count > 1 or paused)
 *   PAUSE      u8 paused               -> (nothing)
 *   BUTTON     u32 port, u32 id, u8 pressed -> (nothing)
 *   SAVE       (none)                  -> blob state
 *   RESTORE    blob state              -> (nothing)
 *   CHEATS     u32 n, n x (u32 index, u8 enabled, str code)
 *              -> u32 n_failed, n_failed x u32 index
 *   RESET      (none)                  -> (nothing)
 *   OPTIONS    (none)                  -> u32 n, n x (str key, str default,
 *                                         str value, u8 visible)
 *   SET_OPTION str key, str value      -> u8 matched
 *   CLOSE      (none)                  -> (nothing); the host then exits 0
 *   ANALOG     u32 port, u32 stick, u32 axis, i32 value -> (nothing)
 *   MOUSE_MOVE i32 dx, i32 dy          -> (nothing)
 *   MOUSE_BTN  u32 id, u8 pressed      -> (nothing)
 *   KEY        u32 keycode, u8 pressed, u32 character, u32 modifiers
 *                                      -> (nothing)
 *   POINTER    i32 x, i32 y, u8 pressed -> (nothing)
 *
 * The host exits 0 when its input reaches EOF (the app went away), so it
 * never outlives the app. A core crash kills the host; the app sees EOF on
 * the response stream and reads the exit status to classify it.
 */
#ifndef EZCORE_CORE_HOST_PROTOCOL_H
#define EZCORE_CORE_HOST_PROTOCOL_H

#define EZH_PROTOCOL_VERSION 1

#define EZH_OK 0
#define EZH_ERROR 1

#define EZH_OP_OPEN 1
#define EZH_OP_FRAME 2
#define EZH_OP_PAUSE 3
#define EZH_OP_BUTTON 4
#define EZH_OP_SAVE 5
#define EZH_OP_RESTORE 6
#define EZH_OP_CHEATS 7
#define EZH_OP_RESET 8
#define EZH_OP_OPTIONS 9
#define EZH_OP_SET_OPTION 10
#define EZH_OP_CLOSE 11
#define EZH_OP_ANALOG 12
#define EZH_OP_MOUSE_MOVE 13
#define EZH_OP_MOUSE_BTN 14
#define EZH_OP_KEY 15
#define EZH_OP_POINTER 16

/* Never sent by the app; lets the tests prove an unknown op is an error. */
#define EZH_OP_BOGUS_FOR_TEST 250

/* Largest request body the host accepts (a save state is the big one). */
#define EZH_MAX_REQUEST (256u * 1024u * 1024u)

#endif
