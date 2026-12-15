import SwiftUI

enum SidebarItem: Hashable {
    case mixer
    case output(String)
    case input(String)
}

struct RootView: View {
    @Environment(MixerStore.self) private var store
    @State private var selection: SidebarItem? = .mixer

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Mixer", systemImage: "slider.horizontal.3")
                    .tag(SidebarItem.mixer)
                Section("Uscite") {
                    ForEach(store.outputDevices) { device in
                        DeviceRow(device: device, direction: .output, isDefault: device.id == store.defaultOutputID)
                            .tag(SidebarItem.output(device.uid))
                    }
                }
                Section("Ingressi") {
                    ForEach(store.inputDevices) { device in
                        DeviceRow(device: device, direction: .input, isDefault: device.id == store.defaultInputID)
                            .tag(SidebarItem.input(device.uid))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            detail
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { BoostLockButton() }
        }
    }

    @ViewBuilder private var detail: some View {
        switch selection {
        case .output(let uid):
            if let device = store.outputDevices.first(where: { $0.uid == uid }) {
                OutputDeviceView(device: device).id(uid)
            } else { unavailable }
        case .input(let uid):
            if let device = store.inputDevices.first(where: { $0.uid == uid }) {
                InputDeviceView(device: device).id(uid)
            } else { unavailable }
        default:
            MixerView()
        }
    }

    private var unavailable: some View {
        ContentUnavailableView("Dispositivo scollegato", systemImage: "cable.connector.slash",
                               description: Text("Ricollega il dispositivo per modificarne le impostazioni."))
    }
}

struct DeviceRow: View {
    let device: AudioDevice
    let direction: AudioDirection
    let isDefault: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(1)
                if isDefault {
                    Text(direction == .output ? "Uscita attuale" : "Ingresso attuale")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: device.symbol(for: direction))
        }
        .help("\(device.name) · \(device.transportName)")
    }
}

struct BoostLockButton: View {
    @Environment(MixerStore.self) private var store

    var body: some View {
        Toggle(isOn: Binding(get: { store.boostUnlocked }, set: { store.setBoostUnlocked($0) })) {
            Label(store.boostUnlocked ? "Oltre 100 % consentito" : "Limitato a 100 %",
                  systemImage: store.boostUnlocked ? "lock.open.fill" : "lock.fill")
                .contentTransition(.symbolEffect(.replace))
        }
        .toggleStyle(.button)
        .tint(store.boostUnlocked ? .orange : nil)
        .help(store.boostUnlocked
              ? "I volumi possono arrivare al 200 %. Fai clic per tornare al limite del 100 %."
              : "Fai clic per consentire volumi fino al 200 %.")
    }
}
