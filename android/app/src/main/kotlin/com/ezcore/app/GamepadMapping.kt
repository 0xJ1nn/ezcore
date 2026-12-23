package com.ezcore.app

/**
 * Pure gamepad rules for the Android runner, with no Android import so the
 * mapping can be read and tested on its own.
 *
 * The vocabulary and signs follow lib/services/gamepad.dart: codes are
 * a b x y up down left right lb rb lt rt start select l3 r3, and analog
 * values are -1..1 with down and right positive. Android's MotionEvent axes
 * already use that sign, unlike Apple's GameController (where Y is
 * up-positive and the shared Swift bridge inverts it).
 */
object GamepadMapping {
    /** Deflection past which a stick counts as a direction. */
    const val stickThreshold = 0.5f

    /** Analog trigger press point. */
    const val triggerThreshold = 0.5f

    /** One code for an axis past [threshold], or null inside it. */
    fun direction(
        value: Float,
        positive: String,
        negative: String,
        threshold: Float = stickThreshold,
    ): String? {
        if (value.isNaN()) return null
        return when {
            value > threshold -> positive
            value < -threshold -> negative
            else -> null
        }
    }

    /** Direction codes for one stick axis named lx, ly, rx or ry. */
    fun stickCodes(name: String, value: Float): Set<String> = when (name) {
        "lx", "rx" -> setOfNotNull(direction(value, "right", "left"))
        "ly", "ry" -> setOfNotNull(direction(value, "down", "up"))
        else -> emptySet()
    }

    /** An axis reading as the `axis` channel sends it. */
    fun axisValue(value: Float): Double =
        if (value.isNaN()) 0.0 else value.coerceIn(-1.0f, 1.0f).toDouble()

    /**
     * Trigger codes from the analog trigger readings. A pad may report L2/R2
     * as buttons, as AXIS_LTRIGGER/AXIS_RTRIGGER, or as AXIS_BRAKE/AXIS_GAS;
     * the caller passes the strongest reading per side, so every layout
     * yields the same lt/rt codes.
     */
    fun triggerCodes(left: Float, right: Float): Set<String> {
        val out = mutableSetOf<String>()
        if (!left.isNaN() && left > triggerThreshold) out.add("lt")
        if (!right.isNaN() && right > triggerThreshold) out.add("rt")
        return out
    }

    /** Releases for a pad that went away, sorted for a deterministic order. */
    fun releaseCodes(held: Set<String>): List<String> = held.sorted()
}

/**
 * Which controller is which player, mirroring lib/services/pad_ports.dart:
 * the first pad takes port 0, a pad keeps its port while connected, a
 * disconnect frees it, and a fifth pad shares the last port. Pads are told
 * apart by device id: two controllers of the same model have the same name.
 */
class PadPorts(private val capacity: Int = 4) {
    private val assigned = mutableMapOf<Int, Int>()

    fun portOf(deviceId: Int): Int {
        assigned[deviceId]?.let { return it }
        var port = 0
        while (port < capacity - 1 && assigned.containsValue(port)) port++
        assigned[deviceId] = port
        return port
    }

    fun release(deviceId: Int) {
        assigned.remove(deviceId)
    }

    fun clear() = assigned.clear()
}

/** What one connected pad holds and its last analog readings. */
class PadState(val name: String, val port: Int) {
    /** Codes held through key events. */
    val held = mutableSetOf<String>()

    /** Codes held through stick, d-pad or trigger motion. */
    val analogHeld = mutableSetOf<String>()

    /** Last analog value sent per axis, so only a change crosses the channel. */
    val axes = mutableMapOf<String, Double>()
}
