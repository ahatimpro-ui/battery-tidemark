import SwiftUI
import TidemarkCore

struct PanelView: View {
  @EnvironmentObject var m: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      ForEach(m.conflicts, id: \.id) { conflictCard($0) }
      if !m.helperInstalled || m.helperOutdated { installCard }
      else if !m.helperAlive { warning(L("The helper isn't responding. Try reinstalling it from the menu below.")) }
      if !m.errors.isEmpty, m.helperAlive { warning(m.errors.joined(separator: "\n")) }
      limitCard
      actions
      options
      healthCard
      footer
    }
    .padding(14)
    .frame(width: 340)
    .disabled(m.busy)
  }

  // MARK: Header

  private var header: some View {
    HStack(alignment: .center, spacing: 12) {
      BatteryGauge(percent: m.battery?.percent ?? 0, limit: m.config.enabled ? m.config.limit : 100,
                   charging: m.battery?.charging ?? false)
      VStack(alignment: .leading, spacing: 3) {
        Text(m.battery.map { Loc.fmt.percent($0.percent) } ?? L("No battery")).font(.system(size: 26, weight: .semibold, design: .rounded))
        Text(m.headline).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let b = m.battery { PowerFlow(b: b) }
      }
      Spacer(minLength: 0)
    }
  }

  // MARK: Helper

  private var installCard: some View {
    Card {
      VStack(alignment: .leading, spacing: 8) {
        Label(m.helperOutdated ? L("Update the charging helper") : L("Install the charging helper"), systemImage: "lock.shield")
          .font(.headline)
        Text(L("Battery Tidemark needs a small background helper, which runs with administrator rights, to change how your Mac charges. You'll be asked for your password once."))
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Button(m.helperOutdated ? L("Update helper…") : L("Install helper…")) { m.installHelper() }
          .buttonStyle(.borderedProminent)
      }
    }
  }

  /// Another charge limiter is on this Mac.
  private func conflictCard(_ c: Conflict) -> some View {
    Card {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        VStack(alignment: .leading, spacing: 6) {
          Text(c.running
               ? L("%@ is also running. Two charge limiters contradict each other: quit or uninstall one of them.", c.name)
               : L("%@ is installed: its helper can control charging even when the app is closed. Two charge limiters contradict each other: uninstall one of them.", c.name))
            .font(.callout).fixedSize(horizontal: false, vertical: true)
          Button(L("Ignore")) { m.ignore(c) }.controlSize(.small)
        }
      }
    }
  }

  private func warning(_ text: String) -> some View {
    Label(text, systemImage: "exclamationmark.triangle.fill")
      .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
  }

  // MARK: Limit

  private var limitCard: some View {
    Card {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Toggle(isOn: $m.config.enabled) { Text(L("Charge limit")).font(.headline) }
            .toggleStyle(.switch).controlSize(.small)
          Spacer()
          Text(m.config.limit >= 100 ? L("Off (%@)", Loc.fmt.percent(100)) : Loc.fmt.percent(m.config.limit))
            .font(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit()
        }
        Slider(value: Binding(get: { Double(m.config.limit) }, set: { m.config.limit = Int($0.rounded()) }),
               in: 20...100, step: 5)
          .disabled(!m.config.enabled)
        Text(limitHint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var limitHint: String {
    if !m.config.enabled { return L("Off: macOS charges the way System Settings says.") }
    if m.status?.macCalibrating == true {
      return L("macOS is calibrating the battery: it charges to %@ once and ignores every limit until done. Battery Tidemark brings it back to %@ afterwards if Automatic Discharge is on.",
               Loc.fmt.percent(100), Loc.fmt.percent(m.config.limit))
    }
    return L("At %@ the charge is paused and the Mac runs on the charger alone: the battery is neither charged nor used. The limit holds while the Mac sleeps.",
             Loc.fmt.percent(m.config.limit))
  }

  // MARK: Actions

  private var actions: some View {
    let mode = m.status?.mode ?? "normal"
    return HStack(spacing: 8) {
      if mode == "topUp" {
        ActionButton(title: L("Stop top up"), symbol: "xmark.circle", active: true) { m.send("cancel") }
      } else {
        ActionButton(title: L("Top up"), symbol: "bolt.batteryblock", active: false) { m.send("topup") }
      }
      ActionButton(title: L("Run on battery"), symbol: "powerplug", active: m.config.forceDischarge) {
        m.config.forceDischarge.toggle()
      }
      if mode.hasPrefix("calibrate") {
        ActionButton(title: L("Stop calibrating"), symbol: "xmark.circle", active: true) { m.send("cancel") }
      } else {
        ActionButton(title: L("Calibrate"), symbol: "arrow.triangle.2.circlepath", active: false) { m.confirmCalibrate() }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .disabled(!m.helperAlive || !m.config.enabled)
  }

  // MARK: Options

  private var options: some View {
    DisclosureGroup(L("Options")) {
      VStack(alignment: .leading, spacing: 8) {
        Toggle(L("Automatic Discharge: run on battery down to the limit when above it"), isOn: $m.config.dischargeAboveLimit)
        HStack {
          Toggle(L("Heat protection"), isOn: $m.config.heatProtection)
          Spacer()
          Picker("", selection: $m.config.heatThreshold) {
            ForEach([35.0, 38.0, 40.0, 42.0], id: \.self) { Text(Loc.fmt.celsius($0)).tag($0) }
          }
          .labelsHidden().frame(width: 80).disabled(!m.config.heatProtection)
        }
        Toggle(L("Sailing Mode: no small top-ups at the limit"), isOn: $m.config.sailingMode)
        Stepper(L("Charging resumes %@ below the limit (at %@)", Loc.fmt.percent(m.config.sailing),
                  Loc.fmt.percent(max(m.config.limit - m.config.sailing, 1))),
                value: $m.config.sailing, in: 1...20)
          .disabled(!m.config.sailingMode)
        if m.status?.ledControl ?? true {
          Toggle(L("MagSafe light shows Battery Tidemark's status"), isOn: $m.config.magsafeLED)
        }
      }
      .toggleStyle(.checkbox)
      .font(.callout)
      .padding(.top, 6)
    }
    .font(.callout)
  }

  // MARK: Health

  private var healthCard: some View {
    Card {
      if let b = m.battery {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
          GridRow {
            Stat(label: L("Health"), value: (m.appleHealth ?? (b.designCapacity > 0 ? Int((Double(b.fullChargeCapacity) / Double(b.designCapacity) * 100).rounded()) : nil))
              .map { Loc.fmt.percent($0) } ?? "–")
            Stat(label: L("Cycles"), value: "\(b.cycleCount)")
            Stat(label: L("Temperature"), value: b.temperature.map { Loc.fmt.celsius($0, decimals: 1) } ?? "–")
          }
          GridRow {
            Stat(label: L("Condition"), value: m.condition.map { L($0) } ?? "–")
            Stat(label: L("Capacity"), value: Loc.fmt.milliampHours(b.fullChargeCapacity))
            Stat(label: L("Design"), value: Loc.fmt.milliampHours(b.designCapacity))
          }
        }
      } else {
        Text(L("No battery found.")).foregroundStyle(.secondary)
      }
    }
  }

  // MARK: Footer

  private var footer: some View {
    HStack {
      Toggle(L("Open at login"), isOn: Binding(get: { m.launchAtLogin }, set: { m.setLaunchAtLogin($0) }))
        .toggleStyle(.checkbox).font(.caption)
      Spacer()
      Menu {
        if m.helperInstalled {
          Button(L("Reinstall helper…")) { m.installHelper() }
          Button(L("Remove helper and restore macOS settings…")) { m.uninstallHelper() }
        } else {
          Button(L("Install helper…")) { m.installHelper() }
        }
        Divider()
        SettingsMenuItem()
        Button(L("Open Battery Settings")) {
          NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
        }
        Button(L("Show helper log")) {
          NSWorkspace.shared.open(URL(fileURLWithPath: Paths.dir + "/helper.log"))
        }
        Divider()
        Button(L("Quit Battery Tidemark")) { NSApp.terminate(nil) }
      } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
  }
}

// MARK: Components

struct Card<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View {
    content
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
  }
}

struct Stat: View {
  let label: String, value: String
  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(label).font(.caption2).foregroundStyle(.secondary)
      Text(value).font(.callout.weight(.medium)).monospacedDigit()
    }
  }
}

struct ActionButton: View {
  let title: String, symbol: String, active: Bool, action: () -> Void
  var body: some View {
    Button(action: action) {
      VStack(spacing: 4) {
        Image(systemName: symbol).font(.system(size: 15))
        // Two lines for the longer French labels; the row keeps the three buttons the same height.
        Text(title).font(.caption2).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, 7)
      .background(RoundedRectangle(cornerRadius: 9).fill(active ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

struct PowerFlow: View {
  let b: BatteryInfo
  var body: some View {
    // Four values can overflow the line, mostly in French ("52,0 W"): then show whole watts rather than cut the time.
    ViewThatFits(in: .horizontal) {
      line(compact: false)
      line(compact: true)
    }
    .font(.caption).foregroundStyle(.secondary)
  }
  private func line(compact: Bool) -> some View {
    let w = b.batteryWatts
    return HStack(spacing: 8) {
      if b.pluggedIn, b.systemInMW > 0 { flow("powerplug", Loc.fmt.watts(Double(b.systemInMW) / 1000, compact: compact)) }
      if b.systemLoadMW > 0 { flow("laptopcomputer", Loc.fmt.watts(Double(b.systemLoadMW) / 1000, compact: compact)) }
      if abs(w) >= 0.1 { flow(w > 0 ? "arrow.up.circle" : "arrow.down.circle", Loc.fmt.watts(w, signed: true, compact: compact)) }
      if let mins = b.minutesRemaining, b.charging || !b.pluggedIn {
        flow("clock", Loc.fmt.duration(minutes: mins))
      }
    }
  }
  private func flow(_ symbol: String, _ text: String) -> some View {
    HStack(spacing: 2) { Image(systemName: symbol); Text(text).monospacedDigit() }
  }
}

struct BatteryGauge: View {
  let percent: Int, limit: Int, charging: Bool
  var body: some View {
    ZStack(alignment: .bottom) {
      RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.6), lineWidth: 2)
      GeometryReader { g in
        let h = g.size.height
        ZStack(alignment: .bottom) {
          RoundedRectangle(cornerRadius: 4)
            .fill(fill)
            .frame(height: max(3, h * CGFloat(percent) / 100))
          if limit < 100 {
            Rectangle().fill(Color.primary.opacity(0.7)).frame(height: 1.5)
              .offset(y: -h * CGFloat(limit) / 100)
          }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
      }
      .padding(4)
      if charging { Image(systemName: "bolt.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.white).shadow(radius: 1).padding(.bottom, 20) }
    }
    .frame(width: 36, height: 62)
    .overlay(alignment: .top) { RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.6)).frame(width: 14, height: 4).offset(y: -5) }
  }
  private var fill: Color { percent <= 15 ? .red : (percent > limit ? .orange : .green) }
}
