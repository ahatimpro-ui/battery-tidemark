import SwiftUI
import TidemarkCore

@main
struct BatteryTidemarkApp: App {
  @StateObject private var model = AppModel()

  init() {
    // Developer aid: `BatteryTidemark --snapshot out.png [dark]` renders the panel to an image and quits.
    let a = CommandLine.arguments
    if let i = a.firstIndex(of: "--snapshot"), i + 1 < a.count {
      let view = PanelView().environmentObject(AppModel())
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, a.contains("dark") ? .dark : .light)
      let r = ImageRenderer(content: view); r.scale = 2
      if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[i + 1]))
      }
      exit(0)
    }
  }
  var body: some Scene {
    MenuBarExtra {
      PanelView().environmentObject(model)
    } label: {
      Image(systemName: model.menuSymbol)
      Text(model.menuText)
    }
    .menuBarExtraStyle(.window)

    Settings {
      SettingsView().environmentObject(model.notifier)
    }
  }
}
