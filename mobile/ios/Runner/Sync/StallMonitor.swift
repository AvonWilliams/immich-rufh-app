import Foundation

final class StallMonitor: Sendable {
  private let hasActivity = Mutex(false)

  func recordActivity() {
    hasActivity.withLock { $0 = true }
  }

  func waitForStall(checkInterval: TimeInterval, idleChecks: Int) async throws {
    var idle = 0
    while idle < idleChecks {
      try await Task.sleep(nanoseconds: UInt64(checkInterval * 1_000_000_000))
      idle = takeActivity() ? 0 : idle + 1
    }
  }

  private func takeActivity() -> Bool {
    return hasActivity.withLock { hasActivity in
      defer { hasActivity = false }
      return hasActivity
    }
  }
}
