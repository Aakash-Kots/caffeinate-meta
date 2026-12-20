import ArgumentParser
import CaffeinateCore
import Foundation

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check the setup and show what macOS sees right now.")

    func run() throws {
        let power = PowerStatus.current()
        print("Power:        \(describe(power))")
        print("Lid:          \(LidSensor.read().rawValue)")
        print("Thermal:      \(ThermalLevel.current())")

        do {
            let configuration = try Configuration.load()
            let state = FileManager.default.fileExists(atPath: Paths.configFile.path) ? "" : " (not present, using defaults)"
            print("Config:       \(Paths.configFile.path)\(state)")
            print("Lid-closed:   \(configuration.wake.lidClosedMode ? "on (works only with the privileged helper in the Developer ID-signed app)" : "off")")
        } catch {
            print("Config:       \(Paths.configFile.path) is invalid: \(error)")
        }

        if let response = try? SocketClient.send(.status, to: Paths.socket), response.ok {
            let held = if response.status?.pausedUntil != nil {
                "paused"
            } else {
                response.status?.assertionHeld == true ? "keeping the Mac awake" : "idle"
            }
            print("Service:      running, \(held)")
        } else {
            print("Service:      not running (socket \(Paths.socket))")
        }

        if power.source == .battery {
            print("\nNote: on battery, closing the lid sleeps the Mac even while the service holds its assertion.")
        }
    }
}
