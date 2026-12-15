import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let overlayController = OverlayController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        overlayController.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        overlayController.stop()
    }

    // MARK: - Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "snowflake",
                                   accessibilityDescription: "SnowMac")
            button.toolTip = "SnowMac — снег на рабочем столе"
        }
        item.menu = buildMenu()
        statusItem = item
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        let toggle = NSMenuItem(title: "Снег", action: #selector(toggleSnow), keyEquivalent: "s")
        toggle.target = self
        menu.addItem(toggle)

        let caps = NSMenuItem(title: "Накопление на окнах", action: #selector(toggleAccumulation), keyEquivalent: "")
        caps.target = self
        menu.addItem(caps)

        menu.addItem(.separator())

        let intensityItem = NSMenuItem(title: "Интенсивность", action: nil, keyEquivalent: "")
        let intensityMenu = NSMenu()
        for (index, preset) in SnowIntensity.allCases.enumerated() {
            let item = NSMenuItem(title: preset.title,
                                  action: #selector(selectIntensity(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = index
            intensityMenu.addItem(item)
        }
        intensityItem.submenu = intensityMenu
        menu.addItem(intensityItem)

        let windItem = NSMenuItem(title: "Ветер", action: nil, keyEquivalent: "")
        let windMenu = NSMenu()
        for (index, preset) in WindStrength.allCases.enumerated() {
            let item = NSMenuItem(title: preset.title,
                                  action: #selector(selectWind(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = index
            windMenu.addItem(item)
        }
        windItem.submenu = windMenu
        menu.addItem(windItem)

        menu.addItem(.separator())

        let login = NSMenuItem(title: "Запускать при входе", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        menu.addItem(login)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Выход", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    // MARK: - Actions

    @objc private func toggleSnow() {
        Settings.shared.snowEnabled.toggle()
    }

    @objc private func toggleAccumulation() {
        Settings.shared.accumulationEnabled.toggle()
    }

    @objc private func selectIntensity(_ sender: NSMenuItem) {
        let all = SnowIntensity.allCases
        guard all.indices.contains(sender.tag) else { return }
        Settings.shared.intensity = all[sender.tag]
    }

    @objc private func selectWind(_ sender: NSMenuItem) {
        let all = WindStrength.allCases
        guard all.indices.contains(sender.tag) else { return }
        Settings.shared.wind = all[sender.tag]
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Не удалось изменить автозапуск"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

// MARK: - NSMenuDelegate

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        let settings = Settings.shared
        for item in menu.items {
            switch item.action {
            case #selector(toggleSnow):
                item.state = settings.snowEnabled ? .on : .off
            case #selector(toggleAccumulation):
                item.state = settings.accumulationEnabled ? .on : .off
            case #selector(toggleLaunchAtLogin):
                item.state = SMAppService.mainApp.status == .enabled ? .on : .off
            default:
                break
            }
            if let submenu = item.submenu {
                for sub in submenu.items {
                    if sub.action == #selector(selectIntensity(_:)) {
                        let all = SnowIntensity.allCases
                        sub.state = (all.indices.contains(sub.tag) && all[sub.tag] == settings.intensity) ? .on : .off
                    } else if sub.action == #selector(selectWind(_:)) {
                        let all = WindStrength.allCases
                        sub.state = (all.indices.contains(sub.tag) && all[sub.tag] == settings.wind) ? .on : .off
                    }
                }
            }
        }
    }
}
