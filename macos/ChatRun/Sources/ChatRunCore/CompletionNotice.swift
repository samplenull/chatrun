import Foundation

public struct CompletionNotice: Equatable {
    public let title: String
    public let body: String

    public static func make(status: RunRecord.Status, duration: TimeInterval?, exitCode: Int32?,
                            enabled: Bool, workspaceActive: Bool) -> CompletionNotice? {
        guard enabled, !workspaceActive else { return nil }
        let title: String
        switch status {
        case .succeeded: title = "Command completed"
        case .failed: title = "Command failed"
        case .interrupted: title = "Command interrupted"
        default: return nil
        }
        let elapsed = duration.flatMap { seconds in
            seconds.isFinite && seconds >= 0
                ? Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds],
                    width: .abbreviated, maximumUnitCount: 2))
                : nil
        }
        let details = [exitCode.map { "Exit \($0)" }, elapsed].compactMap { $0 }
        let body = details.isEmpty ? "Open ChatRun to review the result." : details.joined(separator: " · ")
        return CompletionNotice(title: title, body: body)
    }
}
