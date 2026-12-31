import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    application.applicationSupportsShakeToEdit = false // Disable shake to undo
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PipPlugin") {
      PipPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MuxSavePlugin") {
      MuxSavePlugin.register(with: registrar)
    }
  }
}

/// 本地合并成品 iOS 保存桥：
/// - 默认导出到 Documents/PiliPlus（Info.plist 开启 UIFileSharingEnabled 与
///   LSSupportsOpeningDocumentsInPlace 后在“文件”App 可见）；
/// - UIDocumentPicker 选择目录并保存 security-scoped bookmark（security-scoped 访问）；
/// - 取消选择返回 null；书签失效/授权撤销返回 needsPermission/pickedAuthInvalid；
/// - 写入使用 .piliplus-<jobId>.part 临时文件后改名，取消只删除该临时文件。
final class MuxSavePlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private static let channelName = "piliplus/mux_save"
  private static let bookmarksKey = "piliplus_mux_bookmarks"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = MuxSavePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  private let stateLock = NSLock()
  private var canceledJobs = Set<String>()
  private var bookmarks: [String: Data] = [:]
  private var pendingPickResult: FlutterResult?

  private struct PublishCanceledError: Error {}
  private static let copyBufferSize = 256 * 1024

  override init() {
    super.init()
    if let saved = UserDefaults.standard.dictionary(forKey: Self.bookmarksKey) {
      for (key, value) in saved {
        if let data = value as? Data {
          bookmarks[key] = data
        }
      }
    }
  }

  func handle(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "iosDocumentsPath":
      result(documentsPiliPlusPath())
    case "getFreeSpace":
      result(freeSpace(path: args["path"] as? String))
    case "pickDirectory":
      pickDirectory(result: result)
    case "checkBookmark":
      result(checkBookmark(bookmarkId: args["bookmarkId"] as? String))
    case "publishToDocuments":
      publishToDocuments(args: args, result: result)
    case "publishToPicked":
      publishToPicked(args: args, result: result)
    case "cancelPublish":
      if let jobId = args["jobId"] as? String {
        markCanceled(jobId)
      }
      result(nil)
    case "openSettings":
      openSettings(result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 路径 / 空间

  private func documentsPiliPlusPath() -> String {
    let fm = FileManager.default
    guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
      return ""
    }
    let dir = docs.appendingPathComponent("PiliPlus", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.path
  }

  private func freeSpace(path: String?) -> NSNumber {
    let fm = FileManager.default
    let target: String
    if let path = path, !path.isEmpty, fm.fileExists(atPath: path) {
      target = path
    } else {
      let docs = documentsPiliPlusPath()
      target = docs.isEmpty ? NSHomeDirectory() : docs
    }
    do {
      let attrs = try fm.attributesOfFileSystem(forPath: target)
      if let free = attrs[.systemFreeSize] as? NSNumber {
        return free
      }
    } catch {}
    return NSNumber(value: -1)
  }

  // MARK: - UIDocumentPicker

  private func pickDirectory(result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        result(nil)
        return
      }
      if self.pendingPickResult != nil {
        result(FlutterError(code: "busy", message: "目录选择器正在显示", details: nil))
        return
      }
      guard let presenter = Self.topViewController() else {
        result(nil)
        return
      }
      self.pendingPickResult = result
      let picker = UIDocumentPickerViewController(
        forOpeningContentTypes: [UTType.folder],
        asCopy: false
      )
      picker.delegate = self
      picker.allowsMultipleSelection = false
      presenter.present(picker, animated: true)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishPick(nil)
  }

  func documentPicker(
    _ controller: UIDocumentPickerViewController,
    didPickDocumentsAt urls: [URL]
  ) {
    guard let url = urls.first else {
      finishPick(nil)
      return
    }
    let started = url.startAccessingSecurityScopedResource()
    defer {
      if started {
        url.stopAccessingSecurityScopedResource()
      }
    }
    do {
      let data = try url.bookmarkData(
        options: [],
        includingResourceValuesForKeys: nil,
        relativeTo: nil
      )
      let bookmarkId = UUID().uuidString
      bookmarks[bookmarkId] = data
      persistBookmarks()
      finishPick([
        "id": bookmarkId,
        "name": url.lastPathComponent,
      ])
    } catch {
      finishPick(
        FlutterError(code: "bookmark_failed", message: error.localizedDescription, details: nil)
      )
    }
  }

  private func finishPick(_ value: Any?) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      let result = self.pendingPickResult
      self.pendingPickResult = nil
      result?(value)
    }
  }

  private func persistBookmarks() {
    UserDefaults.standard.set(bookmarks, forKey: Self.bookmarksKey)
  }

  private func resolveBookmark(_ bookmarkId: String) -> (URL?, String) {
    guard let data = bookmarks[bookmarkId] else {
      return (nil, "missing")
    }
    var stale = false
    do {
      let url = try URL(
        resolvingBookmarkData: data,
        options: [],
        relativeTo: nil,
        bookmarkDataIsStale: &stale
      )
      if stale {
        return (nil, "stale")
      }
      return (url, "valid")
    } catch {
      return (nil, "stale")
    }
  }

  private func checkBookmark(bookmarkId: String?) -> [String: Any] {
    guard let id = bookmarkId, !id.isEmpty else {
      return ["status": "missing"]
    }
    let resolved = resolveBookmark(id)
    guard let url = resolved.0 else {
      return ["status": resolved.1]
    }
    let started = url.startAccessingSecurityScopedResource()
    defer {
      if started {
        url.stopAccessingSecurityScopedResource()
      }
    }
    if !started {
      return ["status": "revoked"]
    }
    return ["status": "valid"]
  }

  // MARK: - 导出

  private func publishToDocuments(
    args: [String: Any],
    result: @escaping FlutterResult
  ) {
    let dirPath = documentsPiliPlusPath()
    let jobId = args["jobId"] as? String ?? ""
    let stagingPath = args["stagingPath"] as? String ?? ""
    let fileName = args["fileName"] as? String ?? ""
    let conflictPolicy = args["conflictPolicy"] as? String ?? "rename"
    if dirPath.isEmpty || jobId.isEmpty || stagingPath.isEmpty || fileName.isEmpty {
      result(Self.failed("missingName", "缺少保存参数"))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else { return }
      let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
      let outcome = self.publishToDirectory(
        directory: dir,
        jobId: jobId,
        stagingPath: stagingPath,
        fileName: fileName,
        conflictPolicy: conflictPolicy
      )
      self.clearCanceled(jobId)
      DispatchQueue.main.async { result(outcome) }
    }
  }

  private func publishToPicked(
    args: [String: Any],
    result: @escaping FlutterResult
  ) {
    let jobId = args["jobId"] as? String ?? ""
    let bookmarkId = args["bookmarkId"] as? String ?? ""
    let stagingPath = args["stagingPath"] as? String ?? ""
    let fileName = args["fileName"] as? String ?? ""
    let conflictPolicy = args["conflictPolicy"] as? String ?? "rename"
    if jobId.isEmpty || stagingPath.isEmpty || fileName.isEmpty {
      result(Self.failed("missingName", "缺少保存参数"))
      return
    }
    let needsPermission: [String: Any] = [
      "status": "needsPermission",
      "code": "pickedAuthInvalid",
      "message": "保存目录授权已失效，请重新选择",
    ]
    guard let data = bookmarks[bookmarkId] else {
      result(needsPermission)
      return
    }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else { return }
      var stale = false
      let url: URL
      do {
        url = try URL(
          resolvingBookmarkData: data,
          options: [],
          relativeTo: nil,
          bookmarkDataIsStale: &stale
        )
      } catch {
        DispatchQueue.main.async { result(needsPermission) }
        return
      }
      if stale {
        DispatchQueue.main.async { result(needsPermission) }
        return
      }
      let started = url.startAccessingSecurityScopedResource()
      if !started {
        DispatchQueue.main.async { result(needsPermission) }
        return
      }
      defer {
        url.stopAccessingSecurityScopedResource()
      }
      let outcome = self.publishToDirectory(
        directory: url,
        jobId: jobId,
        stagingPath: stagingPath,
        fileName: fileName,
        conflictPolicy: conflictPolicy
      )
      self.clearCanceled(jobId)
      DispatchQueue.main.async { result(outcome) }
    }
  }

  private func publishToDirectory(
    directory: URL,
    jobId: String,
    stagingPath: String,
    fileName: String,
    conflictPolicy: String
  ) -> [String: Any] {
    let fm = FileManager.default
    let staging = URL(fileURLWithPath: stagingPath)
    guard fm.fileExists(atPath: staging.path),
          let attrs = try? fm.attributesOfItem(atPath: staging.path),
          let size = attrs[.size] as? NSNumber,
          size.int64Value > 0
    else {
      return Self.failed("sourceMissing", "暂存成品不存在或为空")
    }
    let nsName = fileName as NSString
    let ext = nsName.pathExtension
    let base = nsName.deletingPathExtension
    var displayName = fileName
    var target = directory.appendingPathComponent(displayName)
    var index = 2
    while fm.fileExists(atPath: target.path) {
      if conflictPolicy == "skip" {
        return ["status": "skipped", "savedName": displayName]
      }
      if conflictPolicy == "overwrite" {
        do {
          try fm.removeItem(at: target)
        } catch {
          return Self.failed("overwriteDenied", "无法覆盖同名文件，请改用自动重命名")
        }
        break
      }
      displayName = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
      target = directory.appendingPathComponent(displayName)
      index += 1
      if index > 100000 {
        return Self.failed("publishFailed", "无法生成不重名文件")
      }
    }
    if isCanceled(jobId) {
      return ["status": "canceled"]
    }
    let temp = directory.appendingPathComponent(".piliplus-\(jobId).part")
    do {
      if fm.fileExists(atPath: temp.path) {
        try fm.removeItem(at: temp)
      }
      fm.createFile(atPath: temp.path, contents: nil)
      let input = try FileHandle(forReadingFrom: staging)
      let output = try FileHandle(forWritingTo: temp)
      defer {
        try? input.close()
        try? output.close()
      }
      while true {
        if isCanceled(jobId) {
          throw PublishCanceledError()
        }
        let data = try input.read(upToCount: Self.copyBufferSize) ?? Data()
        if data.isEmpty {
          break
        }
        try output.write(contentsOf: data)
      }
      try output.synchronize()
      try? output.close()
      try? input.close()
      if isCanceled(jobId) {
        throw PublishCanceledError()
      }
      if fm.fileExists(atPath: target.path) {
        if conflictPolicy == "skip" {
          try? fm.removeItem(at: temp)
          return ["status": "skipped", "savedName": displayName]
        }
        return Self.failed("targetLocked", "目标文件已存在，请重试")
      }
      do {
        try fm.moveItem(at: temp, to: target)
      } catch {
        try? fm.removeItem(at: temp)
        return Self.failed("targetLocked", "目标文件被占用或无法写入")
      }
      return [
        "status": "saved",
        "savedName": displayName,
        "savedPath": target.path,
      ]
    } catch is PublishCanceledError {
      try? fm.removeItem(at: temp)
      return ["status": "canceled"]
    } catch {
      try? fm.removeItem(at: temp)
      let nsError = error as NSError
      if nsError.code == 28 || nsError.code == 640 {
        return Self.failed("insufficientSpace", "存储空间不足，无法写入临时文件")
      }
      return Self.failed("publishFailed", error.localizedDescription)
    }
  }

  private func openSettings(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard let url = URL(string: UIApplication.openSettingsURLString) else {
        result(false)
        return
      }
      UIApplication.shared.open(url, options: [:]) { ok in
        result(ok)
      }
    }
  }

  // MARK: - 取消标记 / 工具

  private func markCanceled(_ jobId: String) {
    stateLock.lock()
    canceledJobs.insert(jobId)
    stateLock.unlock()
  }

  private func isCanceled(_ jobId: String) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return canceledJobs.contains(jobId)
  }

  private func clearCanceled(_ jobId: String) {
    stateLock.lock()
    canceledJobs.remove(jobId)
    stateLock.unlock()
  }

  private static func failed(_ code: String, _ message: String) -> [String: Any] {
    return ["status": "failed", "code": code, "message": message]
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap { $0.windows }
    let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
    var controller = window?.rootViewController
    while let presented = controller?.presentedViewController {
      controller = presented
    }
    return controller
  }
}
