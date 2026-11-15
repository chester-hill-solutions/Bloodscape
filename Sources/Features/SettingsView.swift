import BaseKit
import Foundation
import SwiftUI
import UI

/// The settings panel — an overlay, like history and downloads, because `⌘,` should not open a
/// second window for a handful of switches.
///
/// Settings are edited in place rather than drafted and applied: `BrowserController` persists each
/// change as it lands, so there is no OK/Cancel pair that can disagree with what was saved. The
/// text fields are the one exception — they keep their own copy of what was typed, for the reason
/// spelled out on `homepageText`.
public struct SettingsView: View {
    @Bindable public var controller: BrowserController

    /// Mirrors of the two URL fields. See `homepageText`.
    @State private var homepageDraft = ""
    @State private var newTabDraft = ""

    /// Half-typed host names, kept here until a button or Return commits them.
    @State private var newBlockedHost = ""
    @State private var newAllowedHost = ""

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    generalSection
                    Divider()
                    searchSection
                    Divider()
                    privacySection
                    Divider()
                    downloadsSection
                    Divider()
                    agentSection
                    Divider()
                    advancedSection
                    Divider()
                    aboutSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // A maximum rather than a fixed height: the panel is long enough to need scrolling,
            // but should not stretch to fill a tall window with empty space.
            .frame(maxHeight: 560)
        }
        .frame(width: 560)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
        .onAppear(perform: seedDrafts)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "gearshape").foregroundStyle(.secondary)
            Text("Settings").font(.system(size: 16, weight: .medium))
            Spacer()
            Text("Saved as you go")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Button("Done") { controller.dismissSettings() }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var generalSection: some View {
        section("General") {
            VStack(alignment: .leading, spacing: 10) {
                urlField("Homepage", prompt: "https://example.com", text: homepageText)
                urlField("New tab page", prompt: "https://example.com", text: newTabText)
                Toggle("Reopen the tabs from the last session", isOn: $controller.settings.restoreSessionOnLaunch)
            }
        }
    }

    private var searchSection: some View {
        section("Search") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Search engine", selection: $controller.settings.searchEngine) {
                    ForEach(BrowserSettings.SearchEngine.allCases) { engine in
                        Label(engine.displayName, systemImage: engine.symbol).tag(engine)
                    }
                }
                .pickerStyle(.menu)

                Text("Anything typed in the omnibox that is not an address is sent to \(controller.settings.searchEngine.displayName).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var privacySection: some View {
        section("Privacy") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Block ads and trackers", isOn: $controller.settings.blocksAdsAndTrackers)

                Text(blockingSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("Requests are refused at navigation time, which covers redirects and ad frames but cannot see individual images or scripts inside a page.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                Divider()

                Toggle("Keep me signed in across launches", isOn: $controller.settings.persistSessionCookies)

                Text("New installs default to off; previously saved choices are preserved. When enabled, session-only cookies are kept for the ordinary profile after relaunch. Durable cookies and other site storage are unaffected. A private space always uses an in-memory profile and is never written to disk.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()

                hostList(
                    title: "Always blocked",
                    hosts: controller.settings.additionalBlockedHosts,
                    empty: "Only the built-in list is blocked.",
                    placeholder: "tracker.example",
                    draft: $newBlockedHost,
                    add: addBlockedHost,
                    remove: { controller.removeBlockedHost($0) }
                )

                Divider()

                hostList(
                    title: "Always allowed",
                    hosts: controller.settings.allowedHosts,
                    empty: "No exceptions; every listed host is blocked.",
                    placeholder: "example.com",
                    draft: $newAllowedHost,
                    add: addAllowedHost,
                    remove: { controller.removeAllowedHost($0) }
                )

                Text("An allowed host wins over the blocklist, so a site that breaks with blocking on can be exempted without turning blocking off everywhere.")

                if !controller.pendingSitePermissions.isEmpty {
                    Divider()
                    Text("Waiting for you").font(.caption.weight(.semibold))
                    ForEach(controller.pendingSitePermissions) { notice in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(notice.displayPermission).fontWeight(.medium)
                                Text(notice.origin).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Allow") { controller.decideSitePermission(notice, allowed: true) }
                            Button("Block") { controller.decideSitePermission(notice, allowed: false) }
                        }
                    }
                }
                if !controller.settings.sitePermissions.isEmpty {
                    Button("Reset saved site permissions") { controller.forgetSitePermissions() }
                        .buttonStyle(.link)
                }
            }
        }
    }

    private var downloadsSection: some View {
        section("Downloads") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Save to")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(controller.downloadDirectoryPath)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                Text("Downloads always appear in the downloads panel while they run — nothing is saved silently, so an interrupted download is visible rather than lost.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Tier 2: the loopback listener an agent can reach without spawning a child process.
    ///
    /// This is the one place the port is *sayable* — whether it is on, that it is bound to loopback,
    /// how many clients are connected, the token (shown once), and a way to end every session at
    /// once. `AGENT-SURFACE.md` §7 requires exactly that: the listener must not merely be off by
    /// default, it must be visible when it is on, because an unobservable port is the thing that
    /// section is written against.
    private var agentSection: some View {
        section("Agent access") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(
                    "Let local agents connect over a port",
                    // Bound to the **effective** state, not to the stored setting, and the difference
                    // is the whole point: the listener can also be started by `CRAB_AGENT_HTTP`, and a
                    // toggle reading "off" while a port is open is exactly the failure §7 is written
                    // against — an unobservable listener. Switching it off from here still stops it and
                    // revokes the token, whichever way it was started.
                    isOn: Binding(
                        get: { controller.agentStatus.isEnabled },
                        set: { controller.setAgentHTTPEnabled($0) }
                    )
                )

                HStack(spacing: 6) {
                    Circle()
                        .fill(agentIndicatorColor)
                        .frame(width: 8, height: 8)
                    Text(controller.agentStatus.stateDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let token = controller.revealedAgentToken {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Copy this token now. It is not stored anywhere, so this is the only time it is shown.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        HStack(spacing: 8) {
                            Text(token)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Done") { controller.dismissAgentToken() }
                                .buttonStyle(.link)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }

                if controller.agentStatus.isListening {
                    Button("Disconnect all clients") { controller.disconnectAgentClients() }
                        .buttonStyle(.link)
                }

                Divider()

                Toggle("Remember agent sign-ins after relaunch",
                       isOn: $controller.settings.persistAgentSessions)

                Text("Uses a separate agent profile. Takes effect after relaunch. Tab sharing permissions always expire when the agent disconnects.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                Text("Binds loopback only, and requires a bearer token. Unlike the DevTools port this one **is** authenticated, and switching it off revokes the token — it lives in memory and is never written to disk.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("Agents work in their own profile and space: they can read and drive the tabs they open, and cannot reach yours without your say-so. What they are doing — and anything they need from you — appears in the agent bar at the bottom of the window.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var agentIndicatorColor: Color {
        guard controller.agentStatus.isEnabled else { return .secondary }
        return controller.agentStatus.isListening ? .green : .orange
    }

    /// The one setting that can expose the machine, so it says what it costs rather than reading like
    /// a preference. A browser is the single worst app to leave an unauthenticated debug port open on:
    /// every page you are signed into is reachable through it, and there is no way to password it.
    private var advancedSection: some View {
        section("Advanced") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Allow DevTools (CDP) connections", isOn: $controller.settings.remoteDebuggingEnabled)

                Text("Takes effect after a relaunch. This opens an **unauthenticated** debugging port on this machine. Any local process can then read every page you are signed into, as you. It cannot be password-protected, and it cannot be limited to a separate profile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("Only turn it on if a tool you run needs it. Agents usually want the MCP surface instead, which is granted per session and can be revoked.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)

                Divider()

                Toggle("Keep local crash reports", isOn: $controller.settings.crashReportsEnabled)

                Text("Takes effect after a relaunch. Reports stay on this Mac and are never uploaded. They contain the app version, build, OS and a stack trace — never page content.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var aboutSection: some View {
        section("About") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Engine")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(controller.engineIdentifier)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                }

                Text("Rendering sits behind the EngineBridge seam: the app talks to an engine interface, never to a browser framework directly.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider().padding(.vertical, 2)

                HStack(spacing: 8) {
                    Button("Export Diagnostics…") {
                        Task { await controller.exportDiagnostics() }
                    }
                    .disabled(controller.isExportingDiagnostics)
                    if controller.isExportingDiagnostics {
                        ProgressView().controlSize(.small)
                    }
                }
                if let message = controller.diagnosticsExportMessage {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(ChromeColors.secondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("A redacted archive for support: versions, settings without URLs or secrets, recent logs, and an agent session summary.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: Sections

    /// One settings group. The typography is the sidebar's: a small uppercase heading over the
    /// controls, so the panel reads as the same product rather than as a system preferences sheet.
    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Fields

    private func urlField(_ title: String, prompt: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    /// The homepage field edits a copy of the value rather than the value itself.
    ///
    /// A binding that parsed on every keystroke would rewrite the field as soon as the text became
    /// parseable — `e` normalises to `https://e` — so the cursor would jump mid-word. The copy
    /// keeps exactly what was typed on screen, and only the write path goes through `URL?`, where
    /// an empty field means "no homepage" rather than an empty address.
    private var homepageText: Binding<String> {
        Binding(
            get: { homepageDraft },
            set: { typed in
                homepageDraft = typed
                controller.settings.homepage = Self.url(from: typed)
            }
        )
    }

    private var newTabText: Binding<String> {
        Binding(
            get: { newTabDraft },
            set: { typed in
                newTabDraft = typed
                controller.settings.newTabURL = Self.url(from: typed)
            }
        )
    }

    private func seedDrafts() {
        homepageDraft = controller.settings.homepage?.absoluteString ?? ""
        newTabDraft = controller.settings.newTabURL?.absoluteString ?? ""
    }

    // MARK: Host lists

    private func hostList(
        title: String,
        hosts: [String],
        empty: String,
        placeholder: String,
        draft: Binding<String>,
        add: @escaping () -> Void,
        remove: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            if hosts.isEmpty {
                Text(empty)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(hosts, id: \.self) { host in
                        HStack(spacing: 8) {
                            Text(host)
                                .font(.system(size: 12, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Button {
                                remove(host)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Remove \(host)")
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(placeholder, text: draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func addBlockedHost() {
        // A rejected entry stays in the field so a typo is still there to fix, while an accepted
        // one clears it. The controller rejects duplicates and anything that is not a host.
        if controller.addBlockedHost(newBlockedHost) { newBlockedHost = "" }
    }

    private func addAllowedHost() {
        if controller.addAllowedHost(newAllowedHost) { newAllowedHost = "" }
    }

    private var blockingSummary: String {
        guard controller.settings.blocksAdsAndTrackers else {
            return "Blocking is off — no rules are applied."
        }
        let count = controller.blockedRuleCount
        return "\(count) rule\(count == 1 ? "" : "s") are active."
    }

    /// The write side of the URL fields' round trip.
    private static func url(from typed: String) -> URL? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains(where: \.isWhitespace) else { return nil }

        if let url = URL(string: trimmed), url.scheme != nil { return url }

        // A bare host is still an address, and dropping it would make "example.com" mean
        // "no homepage" for no reason a person could see. `https://` is the assumption this
        // browser already makes in the omnibox.
        guard let url = URL(string: "https://\(trimmed)"), url.host() != nil else { return nil }
        return url
    }
}
