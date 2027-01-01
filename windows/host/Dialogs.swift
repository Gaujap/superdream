// Swift side of the native dialogs, and work that runs while one is open.
import CoreText
import Foundation
import HostNative

enum Icon: Int32 { case plain = 0, warning, error, shield }

/// The index of the chosen button, or nil if the dialog was closed. "Title\nExplanation" makes a large button.
@MainActor func ask(_ heading: String, _ text: String, icon: Icon = .plain, _ buttons: [String]) -> Int? {
  let copies = buttons.map { strdup(InterfaceText.translate($0))! }
  defer { copies.forEach { free($0) } }
  let list: [UnsafePointer<CChar>] = copies.map { UnsafePointer($0) }
  let i = hostAsk(InterfaceText.translate(heading), InterfaceText.translate(text), icon.rawValue, list, Int32(list.count))
  return i < 0 ? nil : Int(i)
}

@MainActor func pick(pack: Bool = false, from folder: String? = nil) -> String? {
  guard let path = hostPick(pack ? 1 : 0, folder?.replacingOccurrences(of: "/", with: "\\")) else { return nil }
  defer { free(path) }
  return String(cString: path)
}

/// Progress of work on another thread, read by the dialog on the main thread.
final class Work: @unchecked Sendable {
  private let lock = NSLock()
  private var fraction = -1.0, text = "", ended = false
  let finished = DispatchSemaphore(value: 0)

  func report(_ fraction: Double?, _ text: String) { lock.withLock { (self.fraction, self.text) = (fraction ?? -1, text) } }
  func end() {
    lock.withLock { ended = true }
    finished.signal()
  }
  var state: (permille: Int32, text: String, ended: Bool) {
    lock.withLock { (fraction < 0 ? -1 : Int32(min(1, fraction) * 1000), text, ended) }
  }
}

private final class Outcome<T>: @unchecked Sendable { var result: Result<T, Error>? }

/// Runs work off the main thread. A dialog with Cancel appears if it takes longer than a moment.
/// Throws CancellationError after Cancel, once the work has really stopped.
@MainActor func perform<T>(_ heading: String, _ body: @escaping @Sendable (Work) async throws -> T) throws -> T {
  let work = Work(), outcome = Outcome<T>()
  let task = Task.detached(priority: .userInitiated) {
    do { outcome.result = .success(try await body(work)) } catch { outcome.result = .failure(error) }
    work.end()
  }
  if work.finished.wait(timeout: .now() + 0.7) == .timedOut {
    let poll: HostPoll = { context, permille, text, capacity in
      let state = Unmanaged<Work>.fromOpaque(context!).takeUnretainedValue().state
      permille.pointee = state.permille
      state.text.withCString { _ = strncpy_s(text, capacity, $0, capacity - 1) }
      return state.ended
    }
    if !hostProgress(heading, poll, Unmanaged.passUnretained(work).toOpaque()) { task.cancel() }
    work.finished.wait()
  }
  return try outcome.result!.get()
}
