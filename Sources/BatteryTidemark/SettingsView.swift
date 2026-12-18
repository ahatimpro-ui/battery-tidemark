import SwiftUI
import TidemarkCore

/// The Settings window, opened from the ••• menu.
struct SettingsView: View {
  var body: some View {
    TabView {
      NotificationSettingsView()
        .tabItem { Label(L("Notifications"), systemImage: "bell.badge") }
    }
    .frame(width: 480)
  }
}

struct NotificationSettingsView: View {
  @EnvironmentObject var n: Notifier

  var body: some View {
    Form {
      Section {
        toggle(.limitReached, L("Charge limit reached"))
        toggle(.topUpDone, L("Charge to %@ finished", Loc.fmt.percent(100)))
        toggle(.chargerUnplugged, L("Charger unplugged during a charge to %@ or a calibration", Loc.fmt.percent(100)))
        toggle(.macCalibrating, L("macOS starts calibrating the battery"))
        toggle(.heatPaused, L("Charging paused by heat protection"))
        toggle(.limitProblem, L("Charge limit not applied, or helper stopped"))
        HStack {
          toggle(.lowBattery, L("Low battery"))
          Spacer()
          Picker("", selection: $n.settings.lowBatteryThreshold) {
            ForEach(NotificationSettings.thresholds, id: \.self) { Text(Loc.fmt.percent($0)).tag($0) }
          }
          .labelsHidden().frame(width: 90).disabled(!n.settings.isOn(.lowBattery))
        }
      } header: {
        Text(L("Send a notification for these events:"))
      } footer: {
        permission
      }
    }
    .formStyle(.grouped)
    .onAppear { n.refreshAuthorization() }
  }

  private func toggle(_ e: NotificationEvent, _ title: String) -> some View {
    Toggle(title, isOn: Binding(get: { n.settings.isOn(e) }, set: { n.settings.set(e, $0) }))
  }

  @ViewBuilder private var permission: some View {
    switch n.authorization {
    case .denied:
      HStack {
        Label(L("Notifications are turned off for Battery Tidemark in System Settings."), systemImage: "bell.slash")
          .foregroundStyle(.secondary)
        Spacer()
        Button(L("Open Notification Settings")) { n.openSystemSettings() }
      }
    case .notDetermined:
      HStack {
        Text(L("macOS asks for permission the first time Battery Tidemark sends a notification.")).foregroundStyle(.secondary)
        Spacer()
        Button(L("Allow Notifications…")) { n.askPermissionIfNeeded() }
      }
    default:
      EmptyView()
    }
  }
}

/// The ••• menu item that opens the Settings window.
struct SettingsMenuItem: View {
  var body: some View {
    if #available(macOS 14, *) { Modern() } else {
      Button(L("Settings…")) {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
      }
    }
  }

  @available(macOS 14, *)
  private struct Modern: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
      // The app has no Dock icon: bring it forward so the window doesn't open behind others.
      Button(L("Settings…")) { NSApp.activate(ignoringOtherApps: true); openSettings() }
    }
  }
}
