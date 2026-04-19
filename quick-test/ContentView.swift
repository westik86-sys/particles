//
//  ContentView.swift
//  quick-test
//
//  Created by Павел Коростелев on 18.04.2026.
//

import SwiftUI
import Security

struct ContentView: View {
    @State private var settings = ParticleSettingsStore.load()
    @State private var isShowingSettings = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
                .ignoresSafeArea()

            ParticleMetalView(settings: settings)
                .ignoresSafeArea()

            Button {
                isShowingSettings = true
            } label: {
                Text("Settings")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
            }
            .foregroundStyle(.white)
            .glassEffect(.regular.tint(.white.opacity(0.14)).interactive(), in: .capsule)
            .contentShape(.capsule)
            .padding(.bottom, 22)
        }
        .sheet(isPresented: $isShowingSettings) {
            ParticleSettingsSheet(settings: $settings)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
        .onChange(of: settings) { _, newValue in
            ParticleSettingsStore.scheduleSave(newValue)
        }
    }
}

private struct ParticleSettingsSheet: View {
    @Binding var settings: ParticleSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Dust") {
                    slider(
                        title: "Density",
                        value: $settings.density,
                        range: 1_500...9_000,
                        step: 100,
                        format: "%.0f"
                    )

                    slider(
                        title: "Brightness",
                        value: $settings.brightness,
                        range: 0.5...3.0,
                        step: 0.05,
                        format: "%.2f"
                    )

                    slider(
                        title: "Particle Size",
                        value: $settings.particleSize,
                        range: 0.6...2.2,
                        step: 0.05,
                        format: "%.2f"
                    )
                }

                Section("Motion") {
                    slider(
                        title: "Drift Speed",
                        value: $settings.driftSpeed,
                        range: 0.2...10.0,
                        step: 0.05,
                        format: "%.2f"
                    )

                    slider(
                        title: "Touch Force",
                        value: $settings.touchForce,
                        range: 0.2...2.5,
                        step: 0.05,
                        format: "%.2f"
                    )

                    slider(
                        title: "Cloud Recovery",
                        value: $settings.cloudRecoverySpeed,
                        range: 0.5...50.0,
                        step: 0.1,
                        format: "%.2f"
                    )
                }

                Section("Performance") {
                    Picker("Frame Rate", selection: $settings.frameRate) {
                        Text("Auto").tag(0.0)
                        Text("24").tag(24.0)
                        Text("30").tag(30.0)
                        Text("60").tag(60.0)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Button("Reset") {
                        settings = ParticleSettings()
                        ParticleSettingsStore.scheduleSave(settings)
                    }
                }
            }
            .navigationTitle("Particle Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .onDisappear {
                ParticleSettingsStore.save(settings)
            }
        }
    }

    private func slider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Slider(value: value, in: range, step: step)
        }
    }
}

private enum ParticleSettingsStore {
    private static let service = "quick-test.particle-settings"
    private static let account = "current"
    private static var pendingSave: DispatchWorkItem?

    static func load() -> ParticleSettings {
        guard let data = readData(),
              let settings = try? JSONDecoder().decode(ParticleSettings.self, from: data) else {
            return ParticleSettings()
        }

        return settings
    }

    static func save(_ settings: ParticleSettings) {
        guard let data = try? JSONEncoder().encode(settings) else {
            return
        }

        let query = baseQuery()
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    static func scheduleSave(_ settings: ParticleSettings) {
        pendingSave?.cancel()

        let workItem = DispatchWorkItem {
            save(settings)
        }
        pendingSave = workItem
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }

    private static func readData() -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            return nil
        }

        return result as? Data
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
