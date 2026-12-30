import CryptoKit
import Photos

final class AssetHashRequest: @unchecked Sendable {
  private enum State {
    case idle
    case running(CheckedContinuation<HashResult?, Never>, PHAssetResourceDataRequestID?)
    case finished(HashResult?)
  }

  private let asset: PHAsset
  private let allowNetworkAccess: Bool
  private let onActivity: @Sendable () -> Void
  private let state = Mutex(State.idle)

  init(asset: PHAsset, allowNetworkAccess: Bool, onActivity: @escaping @Sendable () -> Void) {
    self.asset = asset
    self.allowNetworkAccess = allowNetworkAccess
    self.onActivity = onActivity
  }

  func run() async -> HashResult? {
    return await withTaskCancellationHandler(operation: {
      if Task.isCancelled {
        return nil
      }

      guard let resource = asset.getResource() else {
        return HashResult(assetId: asset.localIdentifier, error: "Cannot get asset resource", hash: nil)
      }

      return await withCheckedContinuation { continuation in
        requestData(for: resource, continuation: continuation)
      }
    }, onCancel: {
      stop(with: nil)
    })
  }

  func failAsStalled() {
    stop(with: HashResult(
      assetId: asset.localIdentifier,
      error: "Stopped waiting for asset data, no progress was made",
      hash: nil
    ))
  }

  private func requestData(for resource: PHAssetResource, continuation: CheckedContinuation<HashResult?, Never>) {
    guard start(continuation) else { return }

    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = allowNetworkAccess
    var downloadProgress = 0.0
    options.progressHandler = { [onActivity] progress in
      guard progress > downloadProgress else { return }
      downloadProgress = progress
      onActivity()
    }

    var hasher = Insecure.SHA1()
    let requestId = PHAssetResourceManager.default().requestData(
      for: resource,
      options: options,
      dataReceivedHandler: { [onActivity] data in
        hasher.update(data: data)
        onActivity()
      },
      completionHandler: { [asset, onActivity] error in
        let result: HashResult? = switch (error) {
        case let e as PHPhotosError where e.code == .userCancelled: nil
        case let .some(e): HashResult(
          assetId: asset.localIdentifier,
          error: "Failed to hash asset: \(e.localizedDescription)",
          hash: nil
        )
        case .none:
          HashResult(
            assetId: asset.localIdentifier,
            error: nil,
            hash: Data(hasher.finalize()).base64EncodedString()
          )
        }
        onActivity()
        self.finish(with: result)
      }
    )

    if !track(requestId) {
      PHAssetResourceManager.default().cancelDataRequest(requestId)
    }
  }

  private func start(_ continuation: CheckedContinuation<HashResult?, Never>) -> Bool {
    let earlyResult: HashResult?? = state.withLock { state in
      if case let .finished(result) = state {
        return .some(result)
      }
      state = .running(continuation, nil)
      return .none
    }

    guard let earlyResult else { return true }
    continuation.resume(returning: earlyResult)
    return false
  }

  private func track(_ requestId: PHAssetResourceDataRequestID) -> Bool {
    return state.withLock { state in
      guard case let .running(continuation, _) = state else { return false }
      state = .running(continuation, requestId)
      return true
    }
  }

  private func stop(with result: HashResult?) {
    guard let requestId = finish(with: result) else { return }
    PHAssetResourceManager.default().cancelDataRequest(requestId)
  }

  @discardableResult
  private func finish(with result: HashResult?) -> PHAssetResourceDataRequestID? {
    let previous = state.withLock { state in
      let previous = state
      if case .finished = state {
        return previous
      }
      state = .finished(result)
      return previous
    }

    guard case let .running(continuation, requestId) = previous else { return nil }
    continuation.resume(returning: result)
    return requestId
  }
}
