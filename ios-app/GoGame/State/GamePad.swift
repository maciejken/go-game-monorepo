import GameController

// A hardware controller — an Xbox Wireless pad, a DualShock 4, a DualSense —
// paired in Settings like any Bluetooth accessory. No entitlement and no
// capability: the framework hands any connected pad to any app that asks.
//
// It reports a held direction and two buttons, which is all the board wants:
// the crosshair already moves the way a pad moves it, because that is what
// the thumb's model was built from. So this knows nothing about aiming and
// the board knows nothing about controllers — the direction arrives as a
// direction and the board treats it as a thumb that happens to be made of
// plastic.
//
// The d-pad and the left stick both steer, since a pad offers both and
// nobody should have to find out which one this app meant. The stick is
// snapped to the same whole directions, past a dead zone well up the
// throw: a grid takes one line at a time, so there is nothing for the
// in-between values to say.
@MainActor
final class GamePad {
    /// The direction being held, in board terms: x rightwards, y downwards,
    /// each -1, 0 or 1. Called with (0, 0) when everything is let go.
    var onDirection: ((Int, Int) -> Void)?
    /// The lower face button — A on an Xbox pad, cross on a PlayStation one.
    var onCommit: (() -> Void)?
    /// The right one: B, or circle.
    var onCancel: (() -> Void)?

    private static let stickDeadZone: Float = 0.5

    private var observers: [NSObjectProtocol] = []
    private var dpadDirection = (0, 0)
    private var stickDirection = (0, 0)

    /// Starts listening, to the pads already connected and to any that
    /// arrive later. Calling it twice changes nothing.
    func listen() {
        guard observers.isEmpty else { return }
        GCController.controllers().forEach(wire)
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { note in
                guard let controller = note.object as? GCController else { return }
                MainActor.assumeIsolated { self.wire(controller) }
            }
        )
        observers.append(
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { _ in
                // A pad that has gone is holding nothing, whatever it was
                // holding when it went.
                MainActor.assumeIsolated {
                    self.dpadDirection = (0, 0)
                    self.stickDirection = (0, 0)
                    self.report()
                }
            }
        )
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        for controller in GCController.controllers() {
            guard let pad = controller.extendedGamepad else { continue }
            pad.dpad.valueChangedHandler = nil
            pad.leftThumbstick.valueChangedHandler = nil
            pad.buttonA.pressedChangedHandler = nil
            pad.buttonB.pressedChangedHandler = nil
        }
        dpadDirection = (0, 0)
        stickDirection = (0, 0)
    }

    private func wire(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        // Where the handlers are called. It is the main queue by default,
        // but the default is not a promise, and everything below touches
        // view state.
        controller.handlerQueue = .main
        // Up is positive on a pad and downwards is positive on a board.
        pad.dpad.valueChangedHandler = { _, x, y in
            MainActor.assumeIsolated {
                self.dpadDirection = (Int(x.rounded()), Int((-y).rounded()))
                self.report()
            }
        }
        pad.leftThumbstick.valueChangedHandler = { _, x, y in
            MainActor.assumeIsolated {
                self.stickDirection = (Self.snap(x), Self.snap(-y))
                self.report()
            }
        }
        pad.buttonA.pressedChangedHandler = { _, _, pressed in
            MainActor.assumeIsolated { if pressed { self.onCommit?() } }
        }
        pad.buttonB.pressedChangedHandler = { _, _, pressed in
            MainActor.assumeIsolated { if pressed { self.onCancel?() } }
        }
    }

    private static func snap(_ value: Float) -> Int {
        guard abs(value) > stickDeadZone else { return 0 }
        return value < 0 ? -1 : 1
    }

    /// The stick while it is off centre, otherwise the d-pad. Whichever the
    /// hand is using is the one saying something, and letting go of it
    /// falls back to the other rather than to nothing.
    private func report() {
        let held = stickDirection == (0, 0) ? dpadDirection : stickDirection
        onDirection?(held.0, held.1)
    }
}
