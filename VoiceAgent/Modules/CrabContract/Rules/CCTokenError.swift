import Foundation

nonisolated struct CCTokenError: LocalizedError, Sendable {
    let message: String
    let statusCode: Int?
    let kind: CCDeviceAuthRules.ErrorKind
    let shouldRetry: Bool
    let requiresRepairing: Bool

    init(
        _ message: String,
        statusCode: Int? = nil,
        kind: CCDeviceAuthRules.ErrorKind = .other,
        shouldRetry: Bool = true,
        requiresRepairing: Bool = false
    ) {
        self.message = message
        self.statusCode = statusCode
        self.kind = kind
        self.shouldRetry = shouldRetry
        self.requiresRepairing = requiresRepairing
    }

    var errorDescription: String? { message }
}
