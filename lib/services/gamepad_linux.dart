// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'pad_ports.dart';

/// Linux physical gamepads over evdev (`/dev/input/event*`).
///
/// No plugins: readable event nodes are decoded directly (`input_event`
/// structs: buttons + dpad keys + absolute sticks) and emitted as
/// canonical vocab transitions (see lib/services/gamepad.dart).
///
/// Adoption is silent and safe: keyboard/mouse nodes are read but their
/// EV_KEY numbers don't intersect the gamepad tables, so they emit
/// nothing; the connection announces only on the first real gamepad
/// event. Nodes without read permission are skipped. Stick deflection
/// normalizes against the axis's true device range (from EVIOCGABS) and
/// only when both extremes have been observed, using a dead band: a
/// reading above 75% of the range is the positive direction, below 25%
/// the negative one, and anything between reports no direction. When
/// the device range is unknown the range is widened from observed
/// samples instead, and stays inactive until the axis has actually
/// moved.
///
/// Pointer motion is decoded but kept off the joypad path: EV_REL
/// (REL_X/REL_Y/REL_WHEEL) is forwarded to the optional [onPointer]
/// callback as raw axis deltas, never as a button and never as a
/// connection announcement (a mouse node streams EV_REL continuously
/// and would otherwise present itself as a gamepad).
///
/// A node is judged a controller ONCE, when it is opened, and only then
/// does it get a player port. The kernel's capability bits say what a
/// node really is: a touchpad, touch screen or tablet announces ABS_X/Y
/// like a pad does, and the motion-sensor node inside a real pad can
/// too, so ABS axes alone prove nothing. See [isControllerCaps].
class LinuxEvdevPads {
  LinuxEvdevPads({
    this.devInputRoot = '/dev/input',
    this.sysInputRoot = '/sys/class/input',
  });

  /// Where the event nodes and their kernel capability files are looked for.
  /// Defaults are the real paths; a test points them at a temporary folder.
  final String devInputRoot;
  final String sysInputRoot;

  bool _running = false;
  Timer? _rescan;
  final _devices = <String, _EvdevDevice>{};
  final _announced = <String>{};

  /// Nodes already judged not to be a controller, so the two-second rescan
  /// does not open them again. An entry is dropped once the node is gone,
  /// so a pad plugged into the same event number later is judged afresh.
  final _rejected = <String>{};

  /// Which player each open device is; a reconnect takes the lowest free one.
  final _ports = PadPorts();

  static const evKey = 1;
  static const evRel = 2;
  static const evAbs = 3;

  // Linux input-event-codes.h button numbers.
  static const keyCodes = <int, String>{
    304: 'a', // BTN_SOUTH
    305: 'b', // BTN_EAST
    307: 'x', // BTN_NORTH
    308: 'y', // BTN_WEST
    310: 'lb', // BTN_TL
    311: 'rb', // BTN_TR
    312: 'lt', // BTN_TL2
    313: 'rt', // BTN_TR2
    314: 'select', // BTN_SELECT
    315: 'start', // BTN_START
    317: 'l3', // BTN_THUMBL
    318: 'r3', // BTN_THUMBR
    544: 'up', // BTN_DPAD_UP
    545: 'down', // BTN_DPAD_DOWN
    546: 'left', // BTN_DPAD_LEFT
    547: 'right', // BTN_DPAD_RIGHT
  };

  // Linux input-event-codes.h codes the node judge reads.
  static const _btnSouth = 0x130; // BTN_SOUTH (BTN_GAMEPAD)
  static const _btnTrigger = 0x120; // BTN_TRIGGER (BTN_JOYSTICK)
  static const _btnTouch = 0x14a; // BTN_TOUCH
  static const _btnToolFirst = 0x140; // BTN_TOOL_PEN
  static const _btnToolLast = 0x14f; // one past BTN_TOOL_QUADTAP
  static const _btnMouseFirst = 0x110; // BTN_LEFT
  static const _btnJoystick = 0x120; // BTN_JOYSTICK
  static const _btnDpadFirst = 0x220; // BTN_DPAD_UP
  static const _btnDpadLast = 0x223; // BTN_DPAD_RIGHT
  static const _btnTriggerHappyFirst = 0x2c0; // BTN_TRIGGER_HAPPY1
  static const _btnTriggerHappyLast = 0x2e7; // BTN_TRIGGER_HAPPY40
  static const _absX = 0x00;
  static const _absY = 0x01;
  static const _absRx = 0x03;
  static const _absPressure = 0x18;
  static const _absMtPositionX = 0x35;
  static const _absMtPositionY = 0x36;
  static const _evKeyBit = 0x01;
  static const _evRelBit = 0x02;

  static const absAxes = <int>{0, 1, 3, 4}; // ABS_X/Y/RX/RY

  /// Pure helper: kernel capability words ("hex words, most significant
  /// first", as `/sys/class/input/eventN/device/capabilities/key` writes them)
  /// as the set of code numbers they stand for.
  ///
  /// Each space-separated word is one machine word of bits, lowest code in
  /// the least significant bit, and the words run from the highest codes to
  /// the lowest. Unreadable words are skipped rather than guessed, so a
  /// malformed file reads as fewer capabilities, never more.
  static Set<int> parseCapabilities(String text) {
    final bits = <int>{};
    final words = text.trim().split(RegExp(r'\s+'));
    for (var i = 0; i < words.length; i++) {
      final word = words[words.length - 1 - i];
      if (word.isEmpty) continue;
      int? value;
      try {
        value = int.parse(word, radix: 16);
      } on FormatException {
        continue;
      }
      // A 64-bit word is the kernel's normal case; a shorter one is a
      // truncated file, and reading only its low bits is still honest.
      for (var bit = 0; bit < 64; bit++) {
        if ((value >> bit) & 1 != 0) bits.add(i * 64 + bit);
      }
    }
    return bits;
  }

  /// Pure helper: whether a node with these capability sets is a game
  /// controller.
  ///
  /// The base is what udev's input_id decides for `ID_INPUT_JOYSTICK`
  /// (behaviour only; the code is our own), because udev already settled the
  /// odd cases: a node with ABS_X/Y and a finger tool is a touchpad, one with
  /// ABS_X/Y and mouse buttons is an absolute mouse, one with a stylus or pen
  /// is a tablet, one with BTN_TOUCH or a direct property is a touch screen,
  /// and a node with no coordinates at all is a joystick when it has joystick
  /// buttons or axes. udev's joystick un-detection is kept too: a keyboard
  /// with a few random joystick bits is not a pad, nor is a tablet pad with a
  /// wheel.
  ///
  /// Two conditions are added on top, both in the "not a controller"
  /// direction, since a wrong yes costs a player slot:
  /// - A pad button must be present at all: BTN_SOUTH or BTN_TRIGGER. An
  ///   ABS-only node (a sensor, a pedal, a pointer) never takes a port.
  /// - A touch tool (BTN_TOUCH or any BTN_TOOL_*) means touchpad, touch
  ///   screen or tablet, never a controller, even when other bits are set.
  static bool isControllerCaps({
    required Set<int> ev,
    required Set<int> key,
    required Set<int> abs,
    required Set<int> rel,
    required Set<int> props,
  }) {
    final hasKeys = ev.contains(_evKeyBit);
    final hasAbsCoordinates = abs.contains(_absX) && abs.contains(_absY);
    final has3dCoordinates = hasAbsCoordinates && abs.contains(0x02);
    var isAccelerometer = props.contains(0x06); // INPUT_PROP_ACCELEROMETER
    if (!hasKeys && has3dCoordinates) isAccelerometer = true;
    if (isAccelerometer) return false;
    final hasPadButton = key.contains(_btnSouth) || key.contains(_btnTrigger);
    final hasTouchTool =
        key.contains(_btnTouch) ||
        key.any((b) => b >= _btnToolFirst && b <= _btnToolLast);
    if (!hasPadButton || hasTouchTool) return false;

    final hasStylus = key.contains(0x14b); // BTN_STYLUS
    final hasPen = key.contains(_btnToolFirst); // BTN_TOOL_PEN
    final fingerButNoPen = key.contains(0x145) && !hasPen; // BTN_TOOL_FINGER
    var hasMouseButton = false;
    for (var b = _btnMouseFirst; b < _btnJoystick && !hasMouseButton; b++) {
      hasMouseButton = key.contains(b);
    }
    final hasRelCoordinates =
        ev.contains(_evRelBit) && rel.contains(0x00) && rel.contains(0x01);
    var hasMtCoordinates =
        abs.contains(_absMtPositionX) && abs.contains(_absMtPositionY);
    if (hasMtCoordinates && abs.contains(0x2f) && abs.contains(0x2e)) {
      hasMtCoordinates = false;
    }
    final isDirect = props.contains(0x01); // INPUT_PROP_DIRECT
    final hasTouch = key.contains(_btnTouch);
    final hasPadButtons = key.contains(0x100) && key.contains(0x101) && !hasPen;
    final hasWheel =
        ev.contains(_evRelBit) && (rel.contains(0x08) || rel.contains(0x06));

    var joystickButtons = 0;
    if (!key.contains(_btnJoystick - 1)) {
      for (var b = _btnJoystick; b < _btnToolFirst; b++) {
        if (key.contains(b)) joystickButtons++;
      }
      for (var b = _btnTriggerHappyFirst; b <= _btnTriggerHappyLast; b++) {
        if (key.contains(b)) joystickButtons++;
      }
      for (var b = _btnDpadFirst; b <= _btnDpadLast; b++) {
        if (key.contains(b)) joystickButtons++;
      }
    }
    var joystickAxes = 0;
    for (var a = _absRx; a < _absPressure; a++) {
      if (abs.contains(a)) joystickAxes++;
    }

    var isTablet = false;
    var isJoystick = false;
    if (hasAbsCoordinates) {
      if (hasStylus || hasPen) {
        isTablet = true;
      } else if (fingerButNoPen && !isDirect) {
        // touchpad
      } else if (hasMouseButton) {
        // absolute mouse
      } else if (hasTouch || isDirect) {
        // touch screen
      } else if (joystickButtons > 0 || joystickAxes > 0) {
        isJoystick = true;
      }
    } else if (joystickButtons > 0 || joystickAxes > 0) {
      isJoystick = true;
    }
    if (hasMtCoordinates) {
      if (hasStylus || hasPen) {
        isTablet = true;
      }
    }
    if (hasPadButtons && hasWheel && !hasRelCoordinates) {
      isTablet = true; // a tablet pad
    }
    if (isJoystick) {
      const wellKnown = [
        0x1d,
        0x3a,
        0x45,
        0x6e,
        0x71,
        0x8c,
        0x8a,
        0x96,
        0xa4,
        0xe0,
      ];
      var knownKeys = 0;
      if (hasKeys) {
        for (final k in wellKnown) {
          if (key.contains(k)) knownKeys++;
        }
      }
      if (knownKeys >= 4 || joystickButtons + joystickAxes < 2) {
        isJoystick = false;
      }
      if (hasWheel && hasPadButtons) isJoystick = false;
    }
    return isJoystick && !isTablet;
  }

  /// Controller, pointer or neither, for a node described by its
  /// capability sets: a controller has BTN_SOUTH or BTN_TRIGGER and is not a
  /// touchpad, touch screen or tablet; a pointer (mouse, touchpad, touch
  /// screen, tablet) has BTN_TOUCH, a BTN_TOOL_* code, mouse buttons or
  /// relative coordinates. The pointer answer keeps [onPointer] working:
  /// EV_REL deltas are only ever delivered from a node opened this way.
  static EvdevNodeKind nodeKind({
    required Set<int> ev,
    required Set<int> key,
    required Set<int> abs,
    required Set<int> rel,
    required Set<int> props,
  }) {
    final controller = isControllerCaps(
      ev: ev,
      key: key,
      abs: abs,
      rel: rel,
      props: props,
    );
    final touch =
        key.contains(_btnTouch) ||
        key.any((b) => b >= _btnToolFirst && b <= _btnToolLast);
    final mouseButton = key.any((b) => b >= _btnMouseFirst && b < _btnJoystick);
    final relative =
        ev.contains(_evRelBit) &&
        (rel.contains(0x00) || rel.contains(0x01) || rel.contains(0x08));
    if (controller) return EvdevNodeKind.controller;
    if (touch || mouseButton || relative) return EvdevNodeKind.pointer;
    return EvdevNodeKind.other;
  }

  // Linux input-event-codes.h relative-axis numbers.
  static const relCodes = <int, String>{
    0: 'rel_x', // REL_X
    1: 'rel_y', // REL_Y
    8: 'rel_wheel', // REL_WHEEL
  };

  /// Pure helper: decodes one 24-byte input_event into (type, code, value).
  static (int, int, int)? parseEvent(Uint8List bytes, [int offset = 0]) {
    if (bytes.length - offset < 24) return null;
    final data = ByteData.sublistView(bytes, offset, offset + 24);
    final type = data.getUint16(16, Endian.host);
    final code = data.getUint16(18, Endian.host);
    final value = data.getInt32(20, Endian.host);
    return (type, code, value);
  }

  /// EVIOCGABS for an axis: `_IOC(READ, 'E', 0x40 + code, absinfo)`.
  ///
  /// 2 << 30 (read) | 24 << 16 (sizeof(struct input_absinfo)) |
  /// 0x45 << 8 ('E') | 0x40 (ABS_X). Correct for the asm-generic ioctl
  /// encoding used by x86/x86-64/arm/arm64/riscv — every Flutter desktop
  /// target this build ships.
  static int evioCgabs(int code) => 0x80184540 + code;

  /// `struct input_absinfo` is six __s32: value, minimum, maximum, fuzz,
  /// flat, resolution. 24 bytes; we read `minimum` and `maximum`.
  static const _absinfoBytes = 24;
  static const _absinfoMinOffset = 4;
  static const _absinfoMaxOffset = 8;

  static DynamicLibrary? _libcCache;
  static bool _libcProbed = false;

  /// libc from the running process, or null when this is not Linux or the
  /// handle cannot be resolved. Probed once; the null answer is cached so
  /// a non-Linux host does not retry per device.
  static DynamicLibrary? _libc() {
    if (_libcProbed) return _libcCache;
    _libcProbed = true;
    try {
      _libcCache = Platform.isLinux ? DynamicLibrary.process() : null;
    } catch (_) {
      _libcCache = null;
    }
    return _libcCache;
  }

  /// The kernel's own per-axis travel range, read once at device open via
  /// the EVIOCGABS ioctl on [path].
  ///
  /// Returns `{axisCode: (min, max)}` for the axes that answered with a
  /// usable range. An EMPTY MAP IS THE FAILURE SIGNAL, not an error: the
  /// ioctl is refused by some devices, by some udev/permission setups, and
  /// unavailable entirely off Linux — callers fall back to widening the
  /// range from observed samples (see [absRange]). A separate handle is
  /// opened for the ioctl because dart:io does not expose the descriptor
  /// behind a [RandomAccessFile]; the node is opened read-only and closed
  /// again immediately, and no event is consumed (only ioctl is issued).
  static Map<int, (int, int)> readAbsRanges(String path) {
    final ranges = <int, (int, int)>{};
    final lib = _libc();
    if (lib == null) return ranges;

    late final void Function(Pointer<Void>) free;
    late final Pointer<Void> Function(int) malloc;
    late final int Function(Pointer<Void>, int) open;
    late final int Function(int) close;
    // ioctl is variadic in C; it is called here through a non-variadic
    // prototype. That is the standard FFI workaround and is safe for
    // glibc/musl, which read the third argument as a plain pointer.
    late final int Function(int, int, Pointer<Void>) ioctl;
    try {
      malloc = lib
          .lookupFunction<
            Pointer<Void> Function(IntPtr),
            Pointer<Void> Function(int)
          >('malloc');
      free = lib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('free');
      open = lib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Int32),
            int Function(Pointer<Void>, int)
          >('open');
      close = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
        'close',
      );
      ioctl = lib
          .lookupFunction<
            Int32 Function(Int32, IntPtr, Pointer<Void>),
            int Function(int, int, Pointer<Void>)
          >('ioctl');
    } catch (_) {
      return ranges; // Symbol missing: treat as ioctl unavailable.
    }

    Pointer<Void>? pathPtr;
    Pointer<Void>? info;
    var fd = -1;
    try {
      final units = path.codeUnits;
      pathPtr = malloc(units.length + 1);
      if (pathPtr == nullptr) return ranges;
      final out = pathPtr.cast<Uint8>();
      for (var i = 0; i < units.length; i++) {
        out[i] = units[i];
      }
      out[units.length] = 0;
      fd = open(pathPtr, 0 /* O_RDONLY */);
      if (fd < 0) return ranges;
      info = malloc(_absinfoBytes);
      if (info == nullptr) return ranges;
      for (final code in absAxes) {
        final buf = info.cast<Uint8>();
        // Zero the struct: a driver that fills only part of it must not
        // leave stale bytes to be read as minimum/maximum.
        for (var i = 0; i < _absinfoBytes; i++) {
          buf[i] = 0;
        }
        if (ioctl(fd, evioCgabs(code), info) != 0) continue;
        final data = info.cast<Int32>();
        final lo = data[_absinfoMinOffset ~/ 4];
        final hi = data[_absinfoMaxOffset ~/ 4];
        if (hi <= lo) continue; // Unusable: keep the observed fallback.
        ranges[code] = (lo, hi);
      }
    } catch (_) {
      // Any failure at all leaves [ranges] as-is (possibly partial); the
      // caller treats a missing axis as "fall back to observed samples".
    } finally {
      if (info != null && info != nullptr) free(info);
      if (pathPtr != null && pathPtr != nullptr) free(pathPtr);
      if (fd >= 0) close(fd);
    }
    return ranges;
  }

  /// Pure helper: the effective (min, max) an absolute axis is normalized
  /// against, given the device's true range and the range observed so far.
  ///
  /// [deviceMin]/[deviceMax] come from EVIOCGABS and are null when that
  /// ioctl did not answer for this axis. When the device range is usable
  /// it wins outright, which is the whole point: a stick at rest (first
  /// sample 0) then normalizes against the axis's real travel, so the
  /// ratio maths is never degenerate and one anomalous spike at connect
  /// can no longer permanently widen the range until every later reading
  /// looks like a small ratio and latches a direction.
  ///
  /// Without a usable device range the observed window is used instead —
  /// the previous behaviour — and it is only meaningful once the axis has
  /// actually moved: at rest the window is zero-width and (0, 0) is
  /// returned, which [stickCode] reports as no direction rather than a
  /// spurious one.
  static (int, int) absRange({
    required int? deviceMin,
    required int? deviceMax,
    required int observedMin,
    required int observedMax,
  }) {
    if (deviceMin != null && deviceMax != null && deviceMax > deviceMin) {
      return (deviceMin, deviceMax);
    }
    if (observedMax > observedMin) return (observedMin, observedMax);
    return (0, 0);
  }

  /// Pure helper: the full absolute-axis decision — the ratio maths the
  /// device used inline, over the effective range from [absRange].
  ///
  /// This is the single seam the calibration tests exercise (no
  /// /dev/input needed): give it the kernel's true range (nulls when
  /// EVIOCGABS did not answer), the observed window so far, and the
  /// reading, and it returns the same code [stickCode] would for that
  /// range. Callers are expected to keep the observed window in sync
  /// exactly as [_EvdevDevice] does.
  static String? absStickCode({
    required int value,
    required int? deviceMin,
    required int? deviceMax,
    required int observedMin,
    required int observedMax,
    required String positive,
    required String negative,
  }) {
    final (lo, hi) = absRange(
      deviceMin: deviceMin,
      deviceMax: deviceMax,
      observedMin: observedMin,
      observedMax: observedMax,
    );
    return stickCode(value, lo, hi, positive, negative);
  }

  /// Pure helper: directional code for a stick axis value, or null inside
  /// the dead band. The value is normalized to 0..1 over [min]..[max];
  /// above 0.75 is the positive direction, below 0.25 the negative one,
  /// and between the two is no direction at all — that is a 50%-wide dead
  /// band centred on the middle, not a 50% threshold. A degenerate range
  /// ([max] <= [min]) also yields null. [positive]/[negative] are the
  /// vocab codes for the axis direction (e.g. right/left for X, down/up
  /// for Y).
  static String? stickCode(
    int value,
    int min,
    int max,
    String positive,
    String negative,
  ) {
    if (max <= min) return null;
    final ratio = (value - min) / (max - min);
    if (ratio > 0.75) return positive;
    if (ratio < 0.25) return negative;
    return null;
  }

  /// Pure helper: emit a release for every code the device still believes
  /// it is holding, so a pad unplugged mid-press cannot leave a direction
  /// stuck down for the rest of the session.
  ///
  /// [held] is the device's key/button set and [stickDirs] its per-axis
  /// direction map (`abs0` -> 'right', `abs1` -> null, ...). A code that
  /// appears in both (a stick direction is also added to `held`) is
  /// released exactly once. Returns the flushed codes, sorted, so callers
  /// and tests get a deterministic result. Neither input is mutated, and a
  /// device holding nothing emits nothing.
  static List<String> releaseOnDisconnect(
    Set<String> held,
    Map<String, String?> stickDirs,
    void Function(String code, bool pressed) onButton,
  ) {
    final out = <String>{
      for (final code in held)
        if (code.isNotEmpty) code,
      for (final dir in stickDirs.values)
        if (dir != null && dir.isNotEmpty) dir,
    }.toList()..sort();
    for (final code in out) {
      onButton(code, false);
    }
    return out;
  }

  /// Pure helper: decodes a relative-axis event into (axis, delta), or
  /// null when the event is not a tracked EV_REL axis. EV_REL values are
  /// signed and unbounded, so they are passed through verbatim rather
  /// than thresholded (see [stickCode] for the absolute-axis case).
  static (String, int)? relDelta(int type, int code, int value) {
    if (type != evRel) return null;
    final axis = relCodes[code];
    if (axis == null) return null;
    return (axis, value);
  }

  void start(
    void Function(String code, bool pressed, {int port}) onButton,
    void Function(bool connected, String name) onConnection, [
    void Function(String axis, int delta)? onPointer,
    void Function(String stickAxis, double value, {int port})? onAxis,
  ]) {
    if (_running) return;
    _running = true;
    _onAxis = onAxis;
    _scan(onButton, onConnection, onPointer);
    _rescan = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _running ? _scan(onButton, onConnection, onPointer) : null,
    );
  }

  /// Analog stick values, -1..1 with down/right positive (libretro's
  /// convention), named lx / ly / rx / ry.
  void Function(String stickAxis, double value, {int port})? _onAxis;

  /// Pure helper: [value] across [min]..[max] as -1..1. A degenerate range
  /// reads as centred.
  static double normalizeAxis(int value, int min, int max) {
    if (max <= min) return 0;
    return (((value - min) / (max - min)) * 2 - 1).clamp(-1.0, 1.0);
  }

  static const stickAxisNames = {0: 'lx', 1: 'ly', 3: 'rx', 4: 'ry'};

  void _scan(
    void Function(String, bool, {int port}) onButton,
    void Function(bool, String) onConnection, [
    void Function(String, int)? onPointer,
  ]) {
    for (var i = 0; i < 32; i++) {
      final path = '$devInputRoot/event$i';
      if (_devices.containsKey(path)) continue;
      if (_rejected.contains(path)) {
        // Judged before: only a node that has actually gone is judged
        // again, so a pad plugged into this number later is still found.
        if (!File(path).existsSync()) _rejected.remove(path);
        continue;
      }
      RandomAccessFile? raf;
      try {
        raf = File(path).openSync(mode: FileMode.read);
      } catch (_) {
        continue; // No permission or not a device node.
      }
      // Judge the node ONCE, before it can take a port: a touchpad, touch
      // screen or tablet announces ABS axes exactly like a pad does, and a
      // pad's motion-sensor node is an accelerometer, so opening first and
      // asking later would hand them player slots a real pad then has to
      // queue behind.
      final kind = classifyNode(path, sysRoot: sysInputRoot);
      if (kind == EvdevNodeKind.other) {
        // Not a controller and not a pointer: keep it closed, unpumped and
        // portless, and do not reopen it every two seconds.
        try {
          raf.closeSync();
        } catch (_) {}
        _rejected.add(path);
        continue;
      }
      final name = 'Gamepad ${path.split('/').last}';
      // Ask the kernel for each ABS axis's true travel range before the
      // first sample arrives. Best effort: readAbsRanges returns an empty
      // map when the ioctl is refused or the host is not Linux, and the
      // device then calibrates from observed samples as before.
      final dev = _EvdevDevice(
        path,
        raf,
        absRanges: LinuxEvdevPads.readAbsRanges(path),
        port: kind == EvdevNodeKind.controller ? _ports.portOf(path) : 0,
      );
      var announced = false;
      void announce() {
        if (!announced) {
          announced = true;
          _announced.add(path);
          onConnection(true, name);
        }
      }

      _devices[path] = dev;
      unawaited(_pump(dev, onButton, announce, onConnection, onPointer));
    }
  }

  /// The kind of the node at [path], read from the kernel's capability files
  /// under [sysRoot] (`<sysRoot>/eventN/device/capabilities/*`).
  ///
  /// The capabilities files are the source udev's input_id reads, so they
  /// decide the same odd cases. When they cannot be read the node is treated
  /// as [EvdevNodeKind.other] -- not a controller, not a pointer -- rather
  /// than guessed at: a node whose nature is unknown must not take a
  /// controller port, and the two-second rescan judges it again once the
  /// files are readable. The EVIOCGBIT ioctl would carry the same bits, but
  /// it needs the descriptor, and dart:io does not expose it.
  static EvdevNodeKind classifyNode(String path, {required String sysRoot}) {
    final name = path.split('/').last;
    final base = '$sysRoot/$name/device';
    Set<int>? read(String file) {
      try {
        return parseCapabilities(File('$base/$file').readAsStringSync());
      } catch (_) {
        return null;
      }
    }

    final ev = read('capabilities/ev');
    final key = read('capabilities/key');
    if (ev == null || key == null) return EvdevNodeKind.other;
    return nodeKind(
      ev: ev,
      key: key,
      abs: read('capabilities/abs') ?? const {},
      rel: read('capabilities/rel') ?? const {},
      props: read('properties') ?? const {},
    );
  }

  Future<void> _pump(
    _EvdevDevice dev,
    void Function(String, bool, {int port}) onButton,
    void Function() announce,
    void Function(bool, String) onConnection, [
    void Function(String, int)? onPointer,
  ]) async {
    // Every event from this device belongs to the player its port was
    // assigned to when it opened.
    void fromDevice(String code, bool pressed) =>
        onButton(code, pressed, port: dev.port);
    try {
      while (_running && _devices[dev.path] == dev) {
        final bytes = await dev.raf.read(24 * 8);
        if (bytes.isEmpty) break; // Device gone.
        for (var off = 0; off + 24 <= bytes.length; off += 24) {
          final parsed = parseEvent(bytes, off);
          if (parsed == null) continue;
          applyEvent(
            dev,
            parsed.$1,
            parsed.$2,
            parsed.$3,
            fromDevice,
            announce,
            onPointer,
            _onAxis,
          );
        }
      }
    } catch (_) {
      // Read errors mean a disconnected device; fall through to cleanup.
    }
    final wasAnnounced = _announced.remove(dev.path);
    if (_devices.remove(dev.path) != null) {
      try {
        await dev.raf.close();
      } catch (_) {}
      // A device that vanishes mid-press never sends its own key-up, so
      // flush whatever it still believed held before announcing the drop.
      // Without this the core keeps reading that direction as pressed for
      // the rest of the session.
      releaseOnDisconnect(dev.held, dev.stickDirs, onButton);
      _ports.release(dev.path);
      // The event number is free again: a different device plugged into it
      // must be judged on its own capabilities, not the old one's.
      _rejected.remove(dev.path);
      if (wasAnnounced && _announced.isEmpty) onConnection(false, '');
    }
  }

  void stop() {
    _running = false;
    _rescan?.cancel();
    _rescan = null;
    for (final dev in _devices.values) {
      try {
        dev.raf.closeSync();
      } catch (_) {}
    }
    _devices.clear();
    _announced.clear();
    _rejected.clear();
    _ports.clear();
  }

  /// Drop every button this poller believes it has emitted, WITHOUT
  /// emitting a release.
  ///
  /// The host can clear input behind the poller's back — the C runtime's
  /// `ezcore_reset` and the worker's pause path both do — while evdev events
  /// are only emitted on *transitions*. A code still held physically would
  /// then appear in both the previous and the current read, produce no
  /// transition, and never be re-sent, so the core reads the control as
  /// released until the user re-presses it.
  ///
  /// Emitting nothing is deliberate: the host already cleared its own state,
  /// so a release would be a lie and would mask the re-press. A no-op when
  /// no device is open.
  void forgetHeld() {
    for (final dev in _devices.values) {
      dev.held.clear();
      dev.stickDirs.clear();
    }
  }

  /// One event from one device, as the pump applies it.
  ///
  /// Kept here, beside the device state it reads and writes, so the whole
  /// decode → transition path is testable with no `/dev/input` node: [dev]
  /// is any [EvdevPadState], [onButton] receives the transitions and
  /// [announce] is told the first time a real control is seen.
  static void applyEvent(
    EvdevPadState dev,
    int type,
    int code,
    int value,
    void Function(String code, bool pressed) onButton,
    void Function() announce, [
    void Function(String axis, int delta)? onPointer,
    void Function(String stickAxis, double value, {int port})? onAxis,
  ]) {
    if (type == evKey) {
      final mapped = keyCodes[code];
      if (mapped == null) return;
      final down = value != 0;
      if (down && dev.held.add(mapped)) {
        announce();
        onButton(mapped, true);
      } else if (!down && dev.held.remove(mapped)) {
        onButton(mapped, false);
      }
      return;
    }
    if (type == evRel) {
      // Pointer motion is NOT a gamepad signal: never a button, never an
      // announcement. Mouse and trackball nodes stream EV_REL constantly,
      // so feeding this to onButton/announce would present the desktop's
      // own pointer as a connected gamepad.
      final rel = relDelta(type, code, value);
      if (rel == null) return;
      onPointer?.call(rel.$1, rel.$2);
      return;
    }
    if (type == evAbs) {
      if (!absAxes.contains(code)) return;
      // Observed window: seeded from the first sample, then only ever
      // widened. This is the FALLBACK path — it is what the kernel
      // range in [deviceRanges] exists to replace, and it stays the
      // behaviour whenever EVIOCGABS did not answer for this axis.
      dev.absMin.putIfAbsent(code, () => value);
      dev.absMax.putIfAbsent(code, () => value);
      if (value < dev.absMin[code]!) dev.absMin[code] = value;
      if (value > dev.absMax[code]!) dev.absMax[code] = value;
      final device = dev.deviceRanges[code];
      final horizontal = code == 0 || code == 3;
      // The analog value, for cores that read sticks. evdev reports down
      // and right as positive, which is libretro's convention too.
      final name = stickAxisNames[code];
      if (name != null && onAxis != null) {
        onAxis(
          name,
          normalizeAxis(
            value,
            device?.$1 ?? dev.absMin[code]!,
            device?.$2 ?? dev.absMax[code]!,
          ),
          port: dev.port,
        );
      }
      final mapped = absStickCode(
        value: value,
        deviceMin: device?.$1,
        deviceMax: device?.$2,
        observedMin: dev.absMin[code]!,
        observedMax: dev.absMax[code]!,
        positive: horizontal ? 'right' : 'down',
        negative: horizontal ? 'left' : 'up',
      );
      final key = 'abs$code';
      final previous = dev.stickDirs[key];
      if (mapped != previous) {
        if (previous != null && dev.held.remove(previous)) {
          onButton(previous, false);
        }
        if (mapped != null && dev.held.add(mapped)) {
          announce();
          onButton(mapped, true);
        }
        dev.stickDirs[key] = mapped;
      }
      return;
    }
  }
}

/// Live state of one evdev device: what it holds, the observed travel
/// window per axis, and the direction each axis last emitted.
///
/// Separate from the file handle so [LinuxEvdevPads.applyEvent] can be
/// driven in a test with a plain state object.
class EvdevPadState {
  EvdevPadState({Map<int, (int, int)> absRanges = const {}, this.port = 0})
    : deviceRanges = absRanges;

  /// The controller port this device drives (0-3), assigned when the device
  /// opens and kept until it disconnects.
  int port;

  /// True per-axis travel range from EVIOCGABS at open, read once. An
  /// axis missing here (or absent entirely when the ioctl failed) falls
  /// back to widening [absMin]/[absMax] from observed samples.
  final Map<int, (int, int)> deviceRanges;
  final held = <String>{};
  final stickDirs = <String, String?>{};
  final absMin = <int, int>{};
  final absMax = <int, int>{};
}

/// One open evdev device: its file handle and the state above.
class _EvdevDevice extends EvdevPadState {
  _EvdevDevice(this.path, this.raf, {super.absRanges, super.port});

  final String path;
  final RandomAccessFile raf;
}

/// What an event node is, judged from its kernel capability bits.
enum EvdevNodeKind {
  /// A game controller: gets a player port and feeds button/stick events.
  controller,

  /// A mouse, touchpad, touch screen or tablet: no player port, but its
  /// EV_REL deltas still reach [LinuxEvdevPads.onPointer].
  pointer,

  /// Anything else (keyboard, hotkey, switch, sensor, unreadable node):
  /// never opened into the poller.
  other,
}
