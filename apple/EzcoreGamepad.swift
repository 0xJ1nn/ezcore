// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import Foundation
import GameController

#if os(macOS)
import FlutterMacOS
#else
import Flutter
#endif

/// GameController elements mapped to the canonical ezcore/gamepad vocabulary
/// (see lib/services/gamepad.dart). Small pure functions, so the rules can be
/// read and asserted in one place and both Apple targets share one copy.
enum EzcoreGamepadMapping {
    /// Deflection past which a stick or d-pad axis counts as a direction.
    static let stickThreshold: Float = 0.5

    /// Direction codes for one axis pair. GameController reports up as
    /// positive; the vocabulary follows libretro, where down is positive, so Y
    /// is inverted here.
    static func stickCodes(x: Float, y: Float) -> Set<String> {
        var out = Set<String>()
        if x > stickThreshold { out.insert("right") } else if x < -stickThreshold { out.insert("left") }
        if y > stickThreshold { out.insert("up") } else if y < -stickThreshold { out.insert("down") }
        return out
    }

    /// Analog values as the `axis` channel expects them: -1..1 with down and
    /// right positive, named lx/ly/rx/ry.
    static func stickAxes(x: Float, y: Float, xName: String, yName: String) -> [String: Double] {
        [xName: Double(x), yName: Double(-y)]
    }

    /// The `button` payload: every sender stamps the port it came from.
    static func buttonArguments(code: String, pressed: Bool, port: Int) -> [String: Any] {
        ["code": code, "pressed": pressed, "port": port]
    }

    /// The `axis` payload, with the port, like the button one.
    static func axisArguments(axis: String, value: Double, port: Int) -> [String: Any] {
        ["axis": axis, "value": value, "port": port]
    }
}

/// Which player each pad is. The first pad takes port 0, a pad keeps its port
/// while it stays connected, a disconnect frees it, and a fifth pad shares the
/// last port. Mirrors lib/services/pad_ports.dart so every target numbers pads
/// alike. Pads are told apart by identity: two of the same model share a name.
struct EzcorePadPorts {
    static let capacity = 4
    private var assigned: [ObjectIdentifier: Int] = [:]

    mutating func port(for id: ObjectIdentifier) -> Int {
        if let known = assigned[id] { return known }
        var port = 0
        while port < Self.capacity - 1 && assigned.values.contains(port) { port += 1 }
        assigned[id] = port
        return port
    }

    mutating func release(_ id: ObjectIdentifier) { assigned.removeValue(forKey: id) }

    mutating func clear() { assigned.removeAll() }
}

/// One connected pad: its player, what it holds and its last analog values.
final class EzcorePadState {
    init(controller: GCController, name: String, port: Int) {
        self.controller = controller
        self.name = name
        self.port = port
    }

    let controller: GCController
    let name: String
    let port: Int
    var held: Set<String> = []
    var axes: [String: Double] = [:]
}

/// Physical gamepads (MFi / PS / Xbox over Bluetooth or USB) translated to the
/// canonical ezcore/gamepad vocabulary. Every connected pad is followed, each
/// with its own port and held set, and a disconnect releases only that pad.
final class GamepadBridge {
    private let channel: FlutterMethodChannel
    private var ports = EzcorePadPorts()
    private var observations: [NSObjectProtocol] = []
    private var pads: [ObjectIdentifier: EzcorePadState] = [:]

    init(channel: FlutterMethodChannel) {
        self.channel = channel
        let center = NotificationCenter.default
        observations = [
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
                guard let self, let controller = note.object as? GCController else { return }
                self.attach(controller)
            },
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
                guard let self, let controller = note.object as? GCController else { return }
                self.detach(controller)
            },
        ]
        for controller in GCController.controllers() {
            attach(controller)
        }
    }

    deinit {
        for observation in observations {
            NotificationCenter.default.removeObserver(observation)
        }
    }

    private func attach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        guard pads[id] == nil else { return }
        let name = controller.vendorName ?? "Controller"
        let state = EzcorePadState(controller: controller, name: name, port: ports.port(for: id))
        pads[id] = state
        controller.extendedGamepad?.valueChangedHandler = { [weak self, weak controller] _, _ in
            guard let self, let controller else { return }
            self.poll(controller)
        }
        channel.invokeMethod("connection",
            arguments: ["connected": true, "name": name, "pads": padList()] as [String: Any])
        poll(controller)
    }

    /// The pad sends no key-up when it goes away, so its held codes are
    /// released first; the others keep playing.
    private func detach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        guard let state = pads.removeValue(forKey: id) else { return }
        for code in state.held.sorted() {
            channel.invokeMethod("button",
                arguments: EzcoreGamepadMapping.buttonArguments(code: code, pressed: false, port: state.port))
        }
        ports.release(id)
        channel.invokeMethod("connection",
            arguments: ["connected": false, "name": state.name, "pads": padList()] as [String: Any])
    }

    /// Every connected pad, for the app to give each one a player.
    private func padList() -> [[String: Any]] {
        pads.values.sorted { $0.port < $1.port }
            .map { ["port": $0.port, "name": $0.name] as [String: Any] }
    }

    private func emit(_ code: String, _ pressed: Bool, _ state: EzcorePadState) {
        channel.invokeMethod("button",
            arguments: EzcoreGamepadMapping.buttonArguments(code: code, pressed: pressed, port: state.port))
    }

    private func poll(_ controller: GCController) {
        guard let state = pads[ObjectIdentifier(controller)],
              let pad = controller.extendedGamepad else { return }

        var now = Set<String>()
        func set(_ code: String, _ down: Bool) { if down { now.insert(code) } }
        set("a", pad.buttonA.isPressed)
        set("b", pad.buttonB.isPressed)
        set("x", pad.buttonX.isPressed)
        set("y", pad.buttonY.isPressed)
        set("lb", pad.leftShoulder.isPressed)
        set("rb", pad.rightShoulder.isPressed)
        set("lt", pad.leftTrigger.isPressed)
        set("rt", pad.rightTrigger.isPressed)
        set("start", pad.buttonMenu.isPressed)
        set("select", pad.buttonOptions?.isPressed ?? false)
        set("l3", pad.leftThumbstickButton?.isPressed ?? false)
        set("r3", pad.rightThumbstickButton?.isPressed ?? false)
        now.formUnion(EzcoreGamepadMapping.stickCodes(x: pad.dpad.xAxis.value, y: pad.dpad.yAxis.value))
        now.formUnion(EzcoreGamepadMapping.stickCodes(x: pad.leftThumbstick.xAxis.value, y: pad.leftThumbstick.yAxis.value))
        now.formUnion(EzcoreGamepadMapping.stickCodes(x: pad.rightThumbstick.xAxis.value, y: pad.rightThumbstick.yAxis.value))
        for code in now.subtracting(state.held).sorted() { emit(code, true, state) }
        for code in state.held.subtracting(now).sorted() { emit(code, false, state) }
        state.held = now

        var axes: [String: Double] = [:]
        axes.merge(EzcoreGamepadMapping.stickAxes(
            x: pad.leftThumbstick.xAxis.value, y: pad.leftThumbstick.yAxis.value,
            xName: "lx", yName: "ly")) { $1 }
        axes.merge(EzcoreGamepadMapping.stickAxes(
            x: pad.rightThumbstick.xAxis.value, y: pad.rightThumbstick.yAxis.value,
            xName: "rx", yName: "ry")) { $1 }
        for (name, value) in axes.sorted(by: { $0.key < $1.key }) where state.axes[name] != value {
            channel.invokeMethod("axis",
                arguments: EzcoreGamepadMapping.axisArguments(axis: name, value: value, port: state.port))
        }
        state.axes = axes
    }
}
