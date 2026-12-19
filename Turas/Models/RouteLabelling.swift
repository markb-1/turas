import Foundation

/// The operator name of a route type that carries an agency.
protocol OperatorLabelling {
    var agencyId: String { get }
    var agencyName: String? { get }
}

extension OperatorLabelling {
    /// Agency name for display, falling back to the agency ID.
    var operatorLabel: String {
        if let agencyName, !agencyName.isEmpty {
            return agencyName
        }
        return agencyId.isEmpty ? "Unknown operator" : "Operator \(agencyId)"
    }
}

/// Display helpers shared by the route types that carry an agency and
/// per-direction headsigns.
protocol RouteLabelling: OperatorLabelling {
    var headsignOutbound: String? { get }
    var headsignInbound: String? { get }
}

extension RouteLabelling {
    func headsign(for direction: Int) -> String? {
        let headsign = direction == 0 ? headsignOutbound : headsignInbound
        guard let headsign, !headsign.isEmpty else { return nil }
        return headsign
    }
}
