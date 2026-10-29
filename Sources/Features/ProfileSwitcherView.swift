import BaseKit
import SwiftUI
import UI

/// Profiles are separate browsing identities, each with its own engine request context. Switching
/// selects a space in that profile; it never relabels the current space, because that would move the
/// person's existing tabs into a different cookie jar.
public struct ProfileSwitcherView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "person.2.fill")
                    .foregroundStyle(.secondary)
                Text("Profiles")
                    .font(.system(size: 16, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Each profile has its own cookies, history and sign-ins. Switching profiles changes which space is active; it does not move the tabs you already have.")
                        .font(.caption)
                        .foregroundStyle(ChromeColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 0) {
                        ForEach(controller.switchableProfiles) { profile in
                            profileRow(profile)
                            if profile.id != controller.switchableProfiles.last?.id {
                                Divider()
                            }
                        }
                    }
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("New profile")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ChromeColors.secondaryText)
                            .textCase(.uppercase)
                        HStack(spacing: 8) {
                            TextField("Name", text: $controller.profileDraftName)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { controller.createProfile() }
                            Button("Create") { controller.createProfile() }
                                .disabled(controller.profileDraftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if let error = controller.profileError {
                            Text(error)
                                .font(.caption2)
                                .foregroundStyle(ChromeColors.errorText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16)
            }

            Divider()
            HStack {
                Spacer()
                Button("Close") { controller.isProfileSwitcherPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 480, height: 430)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }

    private func profileRow(_ profile: Profile) -> some View {
        HStack(spacing: 10) {
            Image(systemName: profile.isIncognito ? "eyeglasses" : "person.crop.circle")
                .foregroundStyle(profile.id == controller.activeProfileID ? Color.accentColor : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name)
                    .font(.callout)
                Text(profile.isIncognito ? "Private — storage is not kept" : "Stored on this Mac")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            }
            Spacer()
            if profile.id == controller.activeProfileID {
                Text("Current")
                    .font(.caption2)
                    .foregroundStyle(ChromeColors.secondaryText)
            } else {
                Button("Switch") { controller.switchToProfile(profile.id) }
                    .buttonStyle(.link)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}
