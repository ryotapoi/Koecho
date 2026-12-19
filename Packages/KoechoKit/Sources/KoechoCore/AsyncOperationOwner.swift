import Foundation

public struct AsyncOperationToken: Equatable, Sendable {
  private let id: UUID

  fileprivate init() {
    id = UUID()
  }

  @discardableResult
  public func applyIfCurrent<Result>(
    _ current: AsyncOperationToken?, _ apply: () -> Result
  ) -> Result? {
    guard self == current else { return nil }
    return apply()
  }
}

public struct AsyncOperationOwner {
  public private(set) var current: AsyncOperationToken?

  public init() {}

  public mutating func begin() -> AsyncOperationToken {
    let token = AsyncOperationToken()
    current = token
    return token
  }

  public mutating func invalidate() {
    current = nil
  }

  public func owns(_ token: AsyncOperationToken) -> Bool {
    token == current
  }

  @discardableResult
  public func applyIfCurrent<Result>(
    _ token: AsyncOperationToken, _ apply: () -> Result
  ) -> Result? {
    token.applyIfCurrent(current, apply)
  }
}
