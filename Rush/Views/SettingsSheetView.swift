import SwiftUI

struct SettingsSheetView: View {
    @ObservedObject var settings: GameSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Driving Controls") {
                    Picker("Steering Mode", selection: $settings.controlScheme) {
                        ForEach(ControlScheme.allCases) { scheme in
                            Text(scheme.title).tag(scheme)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(settings.controlScheme.description)
                        .font(.caption)
                        .foregroundColor(.secondary)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Steering Sensitivity")
                            Spacer()
                            Text(String(format: "%.0f%%", settings.steeringSensitivity * 100))
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $settings.steeringSensitivity, in: 0.7...1.35, step: 0.05)
                    }

                    Toggle("Auto-Throttle (Hold Brake Only)", isOn: $settings.autoGas)
                    Toggle("Manual Gear Shift Paddles", isOn: $settings.manualShifting)
                }

                Section("Run Rules") {
                    Picker("Lives per Run", selection: $settings.maxLives) {
                        Text("3 Lives (Classic)").tag(3)
                        Text("5 Lives (Extended)").tag(5)
                    }
                    .pickerStyle(.segmented)

                    Picker("Traffic Density", selection: $settings.trafficMode) {
                        ForEach(TrafficMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Default Camera", selection: $settings.cameraPreset) {
                        ForEach(CameraPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Time of Day", selection: $settings.timeOfDay) {
                        ForEach(TimeOfDay.allCases) { tod in
                            Text(tod.title).tag(tod)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Audio & Feedback") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Engine & Effects Volume")
                            Spacer()
                            Text("\(Int(settings.soundVolume * 100))%")
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $settings.soundVolume, in: 0.0...1.0, step: 0.05)
                    }

                    Toggle("Haptic Feedback (Shifts & Cuts)", isOn: $settings.hapticsEnabled)
                }
            }
            .navigationTitle("Rush Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.glassProminent)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
