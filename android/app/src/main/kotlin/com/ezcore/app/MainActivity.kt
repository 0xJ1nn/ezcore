package com.ezcore.app

import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.hardware.input.InputManager
import android.os.Build
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Device PCM sink for the `ezcore/audio` channel: signed-16 stereo,
/// streaming. Non-blocking writes so a stalled device clips instead of
/// janking the frame loop; the player surfaces errors, never silence.
class MainActivity : FlutterActivity() {
    private var track: AudioTrack? = null
    private var gamepadChannel: MethodChannel? = null
    private var videoBridge: VideoTextureBridge? = null
    private var saveFolder: SaveFolder? = null
    // One state per connected pad: its player port and what it holds, so a
    // disconnect releases only that pad and the others keep playing.
    private val pads = mutableMapOf<Int, PadState>()
    private val ports = PadPorts()
    private var inputManager: InputManager? = null
    private val deviceListener = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(deviceId: Int) {}
        override fun onInputDeviceRemoved(deviceId: Int) {
            dropPad(deviceId)
        }
        override fun onInputDeviceChanged(deviceId: Int) {}
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "ezcore/audio")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "start" -> {
                            val rate = (call.argument<Double>("sampleRate") ?: 44100.0)
                                .toInt().coerceIn(8000, 192000)
                            start(rate)
                            result.success(null)
                        }
                        "write" -> {
                            val data = call.arguments as? ByteArray
                                ?: return@setMethodCallHandler result.error(
                                    "audio", "Missing PCM", null)
                            write(data)
                            result.success(null)
                        }
                        "stop" -> {
                            stop()
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("audio", e.message, null)
                }
            }
        // Packaged native locations: cores + runtime ship in jniLibs and
        // resolve here so Dart never hardcodes device paths.
        MethodChannel(engine.dartExecutor.binaryMessenger, "ezcore/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "bundledCoresDir" ->
                        result.success(applicationInfo.nativeLibraryDir)
                    "runtimeRef" -> result.success(mapOf(
                        "kind" to "path",
                        "path" to applicationInfo.nativeLibraryDir +
                            "/libezcore_runtime.so"))
                    else -> result.notImplemented()
                }
            }
        // The display stays on while a game runs; full screen is a computer's
        // choice, a phone's player always fills it.
        MethodChannel(engine.dartExecutor.binaryMessenger, "ezcore/window")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "keepAwake" -> {
                        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        if (call.arguments == true) window.addFlags(flag)
                        else window.clearFlags(flag)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        saveFolder = SaveFolder(this, engine.dartExecutor.binaryMessenger)
        // Video: one SurfaceProducer texture whose ANativeWindow the runtime
        // writes into. Dart receives only the texture id and window handle.
        videoBridge = VideoTextureBridge(engine).also { it.install() }
        // Physical gamepads: Android KeyEvent/MotionEvent translated to the
        // canonical ezcore/gamepad vocabulary (see lib/services/gamepad.dart).
        gamepadChannel =
            MethodChannel(engine.dartExecutor.binaryMessenger, "ezcore/gamepad")
        inputManager = getSystemService(INPUT_SERVICE) as InputManager
        inputManager?.registerInputDeviceListener(deviceListener, null)
    }

    private fun padCode(keyCode: Int): String? = when (keyCode) {
        KeyEvent.KEYCODE_BUTTON_A -> "a"
        KeyEvent.KEYCODE_BUTTON_B -> "b"
        KeyEvent.KEYCODE_BUTTON_X -> "x"
        KeyEvent.KEYCODE_BUTTON_Y -> "y"
        KeyEvent.KEYCODE_BUTTON_L1 -> "lb"
        KeyEvent.KEYCODE_BUTTON_R1 -> "rb"
        KeyEvent.KEYCODE_BUTTON_L2 -> "lt"
        KeyEvent.KEYCODE_BUTTON_R2 -> "rt"
        KeyEvent.KEYCODE_BUTTON_THUMBL -> "l3"
        KeyEvent.KEYCODE_BUTTON_THUMBR -> "r3"
        KeyEvent.KEYCODE_BUTTON_START -> "start"
        KeyEvent.KEYCODE_BUTTON_SELECT, KeyEvent.KEYCODE_BUTTON_MODE -> "select"
        KeyEvent.KEYCODE_DPAD_UP -> "up"
        KeyEvent.KEYCODE_DPAD_DOWN -> "down"
        KeyEvent.KEYCODE_DPAD_LEFT -> "left"
        KeyEvent.KEYCODE_DPAD_RIGHT -> "right"
        else -> null
    }

    private fun isGamepadEvent(event: KeyEvent): Boolean =
        event.source and InputDevice.SOURCE_GAMEPAD == InputDevice.SOURCE_GAMEPAD ||
            event.source and InputDevice.SOURCE_JOYSTICK == InputDevice.SOURCE_JOYSTICK

    private fun padFor(deviceId: Int): PadState {
        pads[deviceId]?.let { return it }
        val name = InputDevice.getDevice(deviceId)?.name ?: "Controller"
        val state = PadState(name, ports.portOf(deviceId))
        pads[deviceId] = state
        gamepadChannel?.invokeMethod(
            "connection",
            mapOf("connected" to true, "name" to name, "pads" to padList()))
        return state
    }

    /** Every connected pad, for the app to give each one a player. */
    private fun padList() = pads.values.map { mapOf("port" to it.port, "name" to it.name) }

    private fun emitButton(pad: PadState, code: String, pressed: Boolean) {
        if (pressed) {
            if (!pad.held.add(code)) return
        } else {
            if (!pad.held.remove(code)) return
        }
        // The stick or trigger already holds this code: nothing changes.
        if (code in pad.analogHeld) return
        gamepadChannel?.invokeMethod(
            "button",
            mapOf("code" to code, "pressed" to pressed, "port" to pad.port))
    }

    /**
     * One pad left: its held codes are released first (a pad unplugged
     * mid-press never sends its own key-up), then its port is freed. The
     * other pads keep their own state, and the app learns who is left.
     */
    private fun dropPad(deviceId: Int) {
        val pad = pads.remove(deviceId) ?: return
        for (code in GamepadMapping.releaseCodes(pad.held + pad.analogHeld)) {
            gamepadChannel?.invokeMethod(
                "button",
                mapOf("code" to code, "pressed" to false, "port" to pad.port))
        }
        pad.held.clear()
        pad.analogHeld.clear()
        ports.release(deviceId)
        gamepadChannel?.invokeMethod(
            "connection",
            mapOf("connected" to false, "name" to pad.name, "pads" to padList()))
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (isGamepadEvent(event)) {
            val pad = padFor(event.deviceId)
            val code = padCode(event.keyCode)
            if (code != null &&
                (event.action == KeyEvent.ACTION_DOWN || event.action == KeyEvent.ACTION_UP)) {
                // Suppress key repeat: only genuine transitions cross the channel.
                if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0 ||
                    event.action == KeyEvent.ACTION_UP) {
                    emitButton(pad, code, event.action == KeyEvent.ACTION_DOWN)
                }
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    /** Strongest reading of the axes that mean the same trigger. */
    private fun triggerValue(event: MotionEvent, axes: IntArray): Float {
        var value = 0f
        for (axis in axes) {
            val v = event.getAxisValue(axis)
            if (!v.isNaN() && v > value) value = v
        }
        return value
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        val source = event.source
        if ((source and InputDevice.SOURCE_JOYSTICK == InputDevice.SOURCE_JOYSTICK ||
                source and InputDevice.SOURCE_GAMEPAD == InputDevice.SOURCE_GAMEPAD) &&
            event.action == MotionEvent.ACTION_MOVE) {
            val pad = padFor(event.deviceId)
            val now = mutableSetOf<String>()
            for ((axis, name) in stickAxes) {
                val value = event.getAxisValue(axis)
                val normalized = GamepadMapping.axisValue(value)
                now.addAll(GamepadMapping.stickCodes(name, value))
                if (pad.axes[name] != normalized) {
                    pad.axes[name] = normalized
                    gamepadChannel?.invokeMethod(
                        "axis",
                        mapOf("axis" to name, "value" to normalized, "port" to pad.port))
                }
            }
            now.addAll(GamepadMapping.stickCodes("lx", event.getAxisValue(MotionEvent.AXIS_HAT_X)))
            now.addAll(GamepadMapping.stickCodes("ly", event.getAxisValue(MotionEvent.AXIS_HAT_Y)))
            now.addAll(GamepadMapping.triggerCodes(
                triggerValue(event, intArrayOf(
                    MotionEvent.AXIS_LTRIGGER, MotionEvent.AXIS_BRAKE)),
                triggerValue(event, intArrayOf(
                    MotionEvent.AXIS_RTRIGGER, MotionEvent.AXIS_GAS))))
            for (code in now - pad.analogHeld) {
                pad.analogHeld.add(code)
                if (code in pad.held) continue
                gamepadChannel?.invokeMethod(
                    "button",
                    mapOf("code" to code, "pressed" to true, "port" to pad.port))
            }
            for (code in pad.analogHeld - now) {
                pad.analogHeld.remove(code)
                if (code in pad.held) continue
                gamepadChannel?.invokeMethod(
                    "button",
                    mapOf("code" to code, "pressed" to false, "port" to pad.port))
            }
            return true
        }
        return super.dispatchGenericMotionEvent(event)
    }

    /** Left/right stick axes and the analog name each one reports. */
    private val stickAxes = mapOf(
        MotionEvent.AXIS_X to "lx",
        MotionEvent.AXIS_Y to "ly",
        MotionEvent.AXIS_Z to "rx",
        MotionEvent.AXIS_RZ to "ry")

    private fun start(rate: Int) {
        stop()
        val minBuf = AudioTrack.getMinBufferSize(
            rate, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)
        require(minBuf > 0) { "Unsupported sample rate $rate" }
        track = if (Build.VERSION.SDK_INT >= 26) {
            AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_GAME)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build())
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(rate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                        .build())
                .setBufferSizeInBytes(minBuf * 2)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
        } else {
            @Suppress("DEPRECATION")
            AudioTrack(
                AudioManager.STREAM_MUSIC, rate,
                AudioFormat.CHANNEL_OUT_STEREO,
                AudioFormat.ENCODING_PCM_16BIT, minBuf * 2,
                AudioTrack.MODE_STREAM)
        }
        track?.play()
    }

    private fun write(data: ByteArray) {
        val t = track ?: throw IllegalStateException("Output not started")
        require(data.isNotEmpty() && data.size % 4 == 0) { "Incomplete stereo PCM" }
        require(data.size <= 262144) { "PCM chunk too large" }
        // Non-blocking: a full device buffer clips this chunk instead of
        // blocking the platform thread (API 21+, always true here).
        t.write(data, 0, data.size, AudioTrack.WRITE_NON_BLOCKING)
    }

    private fun stop() {
        track?.release()
        track = null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (saveFolder?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        inputManager?.unregisterInputDeviceListener(deviceListener)
        pads.clear()
        ports.clear()
        videoBridge?.release()
        videoBridge = null
        saveFolder?.close()
        saveFolder = null
        stop()
        super.onDestroy()
    }
}
