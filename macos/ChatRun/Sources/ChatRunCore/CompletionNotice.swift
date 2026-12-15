import Foundation

public struct CompletionNotice: Equatable {
    public let title: String
    public let body: String

    public static func make(status: RunRecord.Status, duration: TimeInterval?, exitCode: Int32?,
                            enabled: Bool, workspaceActive: Bool) -> CompletionNotice? {
        guard enabled, !workspaceActive, let duration, duration.isFinite, duration >= 10 else { return nil }
        let title: String
        switch status {
        case .succeeded: title = "Command completed"
        case .failed: title = "Command failed"
        case .interrupted: title = "Command interrupted"
        default: return nil
        }
        let elapsed = Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds],
            width: .abbreviated, maximumUnitCount: 2))
        let body = [exitCode.map { "Exit \($0)" }, elapsed].compactMap { $0 }.joined(separator: " · ")
        return CompletionNotice(title: title, body: body)
    }
}
