import ActivityKit
import Foundation

/// Det som låsskärmen och Dynamic Island visar medan Stämma jobbar.
struct StammaActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var doing: String
        /// Räknas upp så länge appen får köra, så att linjen rör sig.
        var pose = 0
        var answer: String?
        var needs = false
    }

    let thread: String
    let title: String
    let since: Date

    var link: URL? { URL(string: "stamma://trad/\(thread)") }
}
