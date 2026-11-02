import EngineBridge
import Testing

@testable import CefEngine

/// The command-line configuration this app hands CEF.
///
/// One switch is load-bearing for the native-surface contract: with the Chrome runtime CEF answers
/// an HTTP auth challenge with Chrome's own login bubble and never calls
/// `CefRequestHandler::GetAuthCredentials` (chromiumembedded/cef#3603), so the `http_auth` surface
/// would simply not exist. `--disable-chrome-login-prompt` is what routes the challenge to the app.
@MainActor
@Suite("CEF command-line configuration")
struct CefConfigurationTests {
    @Test("the Chrome login prompt is disabled so the app can raise the auth surface")
    func chromeLoginPromptIsDisabled() {
        let configuration = CefBackend.makeCefConfiguration(EngineConfiguration())
        #expect(configuration.extraCommandLineSwitches.keys.contains("disable-chrome-login-prompt"))
        // The value is deliberately absent, not the string "": it is a valueless switch, and a
        // dictionary assignment of `nil` would remove the key instead of storing it.
        #expect(configuration.extraCommandLineSwitches["disable-chrome-login-prompt"] == .some(nil))
    }

    @Test("CDP stays off unless asked for, and an ephemeral request uses the switch not the settings port")
    func remoteDebuggingConfiguration() {
        let off = CefBackend.makeCefConfiguration(EngineConfiguration(remoteDebugging: .disabled))
        #expect(off.remoteDebuggingPort == nil)
        #expect(off.extraCommandLineSwitches["remote-debugging-port"] == nil)

        let ephemeral = CefBackend.makeCefConfiguration(EngineConfiguration(remoteDebugging: .ephemeral))
        #expect(ephemeral.remoteDebuggingPort == nil)
        #expect(ephemeral.extraCommandLineSwitches["remote-debugging-port"] == .some("0"))
    }
}
