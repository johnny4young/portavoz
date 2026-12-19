import PortavozCore

public enum CommitmentRadarRouteFocus: Hashable, Sendable {
    case person(PersonID)
    case commitment(CommitmentID)
}
