import Foundation

// macOS で送受信側の実装を個別に実行するため、OS の通信部分だけを置き換える。
public protocol WCSessionDelegate: AnyObject {}
public enum WCSessionActivationState { case activated, inactive, notActivated }

public struct WCSessionFile {
  public let fileURL: URL
  public let metadata: [String: Any]?
  public init(fileURL: URL, metadata: [String: Any]?) {
    self.fileURL = fileURL
    self.metadata = metadata
  }
}

public struct WCSessionFileTransfer {
  public let file: WCSessionFile
  public func cancel() {}
}

public final class WCSession {
  public static let `default` = WCSession()
  public static func isSupported() -> Bool { true }
  public weak var delegate: WCSessionDelegate?
  public let activationState = WCSessionActivationState.activated
  public let isReachable = true
  public let isPaired = true
  public let isWatchAppInstalled = true
  public var receivedApplicationContext: [String: Any] = [:]
  public var applicationContext: [String: Any] = [:]
  public var outstandingFileTransfers: [WCSessionFileTransfer] = []
  public func activate() {}
  public func updateApplicationContext(_ context: [String: Any]) throws {
    applicationContext = context
  }
  public func transferFile(_ url: URL, metadata: [String: Any]?) {
    outstandingFileTransfers.append(.init(file: .init(fileURL: url, metadata: metadata)))
  }
  public func sendMessage(
    _ message: [String: Any], replyHandler: ([String: Any]) -> Void, errorHandler: (Error) -> Void
  ) {
    replyHandler(["transferringFile": true])
  }
}
