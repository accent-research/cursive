import Foundation
import LocalAuthentication

public nonisolated enum WordListAuthResult: Equatable, Sendable {
    case authenticated
    case cancelled
    case passcodeNotSet
    case unavailable
}

public nonisolated protocol WordListAuthenticating: Sendable {
    func canAuthenticate() -> Bool
    func authenticate(reason: String) async -> WordListAuthResult
}

public nonisolated struct SystemWordListAuthenticator: WordListAuthenticating {
    public init() {}

    public func canAuthenticate() -> Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    public func authenticate(reason: String) async -> WordListAuthResult {
        let context = LAContext()
        var preflightError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &preflightError) else {
            return Self.classify(preflightError)
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
                if success {
                    continuation.resume(returning: .authenticated)
                } else {
                    continuation.resume(returning: Self.classify(error as NSError?))
                }
            }
        }
    }

    internal static func classify(_ error: NSError?) -> WordListAuthResult {
        guard let error, error.domain == LAErrorDomain,
              let code = LAError.Code(rawValue: error.code)
        else {
            return .unavailable
        }
        switch code {
        case .userCancel, .systemCancel, .appCancel, .userFallback, .authenticationFailed:
            return .cancelled
        case .passcodeNotSet:
            return .passcodeNotSet
        default:
            return .unavailable
        }
    }
}
