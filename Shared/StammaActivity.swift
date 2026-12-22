import ActivityKit
import Foundation

/// Det som låsskärmen och Dynamic Island visar medan Duet jobbar.
struct StammaActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var doing: String
        var answer: String?
        var needs = false
    }

    let thread: String
    let title: String
    let since: Date

    var link: URL? { URL(string: "stamma://trad/\(thread)") }
}
