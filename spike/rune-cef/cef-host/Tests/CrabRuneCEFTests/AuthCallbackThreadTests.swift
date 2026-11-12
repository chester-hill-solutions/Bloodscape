import Foundation
import XCTest
@testable import CefKit

@MainActor
final class AuthCallbackThreadTests: XCTestCase {
    func testInstalledAuthCallbackCanEnterFromIOThread() async {
        let client = BrowserClient()
        client.makeExtendedHandlers()
        guard let rawHandler = client.requestPointer else {
            XCTFail("request handler was not created")
            return
        }
        let handler = CefUnsafeSendable(rawHandler)
        defer {
            cefRelease(client.jsDialogPointer.map(UnsafeMutableRawPointer.init))
            cefRelease(client.dialogPointer.map(UnsafeMutableRawPointer.init))
            cefRelease(client.contextMenuPointer.map(UnsafeMutableRawPointer.init))
            cefRelease(client.permissionPointer.map(UnsafeMutableRawPointer.init))
            cefRelease(client.requestPointer.map(UnsafeMutableRawPointer.init))
            cefRelease(client.keyboardPointer.map(UnsafeMutableRawPointer.init))
            cefRelease(client.focusPointer.map(UnsafeMutableRawPointer.init))
        }

        let outcome = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let calledOffMainThread = !Thread.isMainThread
                let result = handler.value.pointee.get_auth_credentials?(
                    handler.value, nil, nil, 0, nil, 80, nil, nil, nil
                ) ?? -1
                continuation.resume(returning: (calledOffMainThread, result))
            }
        }

        XCTAssertTrue(outcome.0)
        XCTAssertEqual(outcome.1, 0)
    }
}
