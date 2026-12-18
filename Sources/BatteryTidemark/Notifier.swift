import AppKit
@preconcurrency import UserNotifications
import TidemarkCore

/// Sends Battery Tidemark's notifications. What to send is decided in TidemarkCore (`NotificationEvents`);
/// this class keeps the user's choices, asks macOS for permission and delivers.
@MainActor
final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
  @Published var settings: NotificationSettings {
    didSet {
      guard settings != oldValue else { return }
      UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: Self.defaultsKey)
      // Permission is asked the first time a notification is switched on (or sent), not at launch.
      if NotificationEvent.allCases.contains(where: { settings.isOn($0) && !oldValue.isOn($0) }) { askPermissionIfNeeded() }
    }
  }
  @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined

  private var state = NotificationState()
  private static let defaultsKey = "notifications"
  /// Notifications need the app bundle: `swift run` has none.
  private let center: UNUserNotificationCenter? = Bundle.main.bundlePath.hasSuffix(".app") ? .current() : nil

  override init() {
    settings = UserDefaults.standard.data(forKey: Self.defaultsKey)
      .flatMap { try? JSONDecoder().decode(NotificationSettings.self, from: $0) } ?? NotificationSettings()
    super.init()
    center?.delegate = self
    refreshAuthorization()
  }

  /// Called at every reading of the battery and the helper.
  func observe(_ reading: NotificationSnapshot) {
    for alert in NotificationEvents.detect(reading, settings: settings, now: Date(), state: &state) { deliver(alert) }
  }

  private func deliver(_ alert: NotificationAlert) {
    guard let center else { return }
    let content = UNMutableNotificationContent()
    content.body = NotificationText.body(alert, Loc.strings)
    // One per kind: a newer one replaces the older in Notification Center.
    let request = UNNotificationRequest(identifier: alert.event.rawValue, content: content, trigger: nil)
    center.getNotificationSettings { s in
      switch s.authorizationStatus {
      case .authorized, .provisional:
        center.add(request)
      case .notDetermined:
        center.requestAuthorization(options: [.alert]) { granted, _ in
          if granted { center.add(request) }
          Task { @MainActor in self.refreshAuthorization() }
        }
      default: break
      }
    }
  }

  func askPermissionIfNeeded() {
    guard let center, authorization == .notDetermined else { return }
    center.requestAuthorization(options: [.alert]) { _, _ in Task { @MainActor in self.refreshAuthorization() } }
  }

  func refreshAuthorization() {
    center?.getNotificationSettings { s in
      let status = s.authorizationStatus
      Task { @MainActor in self.authorization = status }
    }
  }

  func openSystemSettings() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
  }

  // Show the banner even while Battery Tidemark's panel is open.
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                          withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    done([.banner, .list])
  }
}
