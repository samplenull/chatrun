/// A context preview is reusable only during editing of the same parsed
/// metadata. New captures and explicit refreshes must inspect Git again.
public struct InputContextPreview {
    public let headers: Headers
    public let resolution: Context.Preview
    public let canPrepare: Bool

    public init(headers: Headers, resolution: Context.Preview, canPrepare: Bool) {
        self.headers = headers
        self.resolution = resolution
        self.canPrepare = canPrepare
    }

    public func isReusable(for headers: Headers, editing: Bool) -> Bool {
        editing && self.headers == headers
    }
}
