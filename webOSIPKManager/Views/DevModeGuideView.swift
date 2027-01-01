import SwiftUI

struct DevModeGuideView: View {
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("LG webOS Developer Mode", systemImage: "tv.and.mediabox.fill")
                        .font(.headline)
                        .foregroundStyle(AppTheme.accent)
                    Text("Follow these steps once on your LG TV to enable direct .ipk installation from your iPhone over Wi-Fi. No computer is required.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("Step-by-Step Setup") {
                guideStep(
                    number: "1",
                    title: "Connect to the Same Wi-Fi",
                    detail: "Make sure your LG webOS TV and your iPhone are connected to the same local Wi-Fi network (avoid guest networks)."
                )
                guideStep(
                    number: "2",
                    title: "Create a Free LG Developer Account",
                    detail: "If you don't have one yet, sign up for a free account on the official LG webOS TV Developer website before signing in on your TV."
                )
                guideStep(
                    number: "3",
                    title: "Download \"Developer Mode\" on Your TV",
                    detail: "Press the Home button on your LG remote, open LG Content Store (or Apps on newer webOS versions), search for \"Developer Mode\" by LG Electronics, and install it."
                )
                guideStep(
                    number: "4",
                    title: "Enable Dev Mode Status",
                    detail: "Open the Developer Mode app on your TV, sign in with your LG Developer account, and switch \"Dev Mode Status\" ON. The TV will restart automatically."
                )
                guideStep(
                    number: "5",
                    title: "Enable Key Server",
                    detail: "After the TV restarts, open Developer Mode again and switch \"Key Server\" ON. Keep the screen open to read your TV's IP Address and 6-character Passphrase."
                )
                guideStep(
                    number: "6",
                    title: "Add Your TV in IPK Manager",
                    detail: "Go back to the TVs tab, tap +, enter TV Name, IP Address, and Dev Mode Passphrase, then tap Test & Connect and Save. Keys are fetched and stored automatically."
                )
            }

            Section("Official Link") {
                if let url = URL(string: "https://webostv.developer.lge.com") {
                    Link(destination: url) {
                        Label("webostv.developer.lge.com", systemImage: "safari")
                    }
                }
            }

            Section("Helpful Tips") {
                tipRow(
                    icon: "clock.arrow.circlepath",
                    title: "Keep Your Session Active",
                    detail: "Developer Mode sessions have a countdown timer on the TV. Open Developer Mode periodically and tap EXTEND to keep installed apps."
                )
                tipRow(
                    icon: "network",
                    title: "Local Network Permission",
                    detail: "If connection fails, open iPhone Settings → Apps → IPK Manager and ensure Local Network is turned ON."
                )
                tipRow(
                    icon: "key.radiowaves.forward",
                    title: "Key Server Not Responding?",
                    detail: "Toggle Key Server OFF and back ON in the Developer Mode app on your TV, then tap Test & Connect again."
                )
                tipRow(
                    icon: "shippingbox.fill",
                    title: "Want Homebrew / Dev Manager Apps?",
                    detail: "Once official Developer Mode is enabled above, you can import and install any compatible .ipk (including Homebrew Channel) directly in the Packages tab."
                )
            }
        }
        .navigationTitle("Setup Guide")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func guideStep(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(AppTheme.accentSoft)
                    .frame(width: 28, height: 28)
                Text(number)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(AppTheme.accent)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
    }

    private func tipRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(AppTheme.accent)
                .frame(width: 24)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}
