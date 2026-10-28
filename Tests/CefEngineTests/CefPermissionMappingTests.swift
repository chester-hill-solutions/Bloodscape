import EngineBridge
import Testing

@testable import CefEngine

@MainActor
@Suite("Permission requests retain their complete scope")
struct CefPermissionMappingTests {
    @Test("camera and microphone together require their own explicit decision")
    func combinedMediaPermission() {
        #expect(CefEngineTab.mapPermission([.camera, .microphone]) == .cameraAndMicrophone)
        #expect(CefEngineTab.mapPermission(.camera) == .camera)
        #expect(CefEngineTab.mapPermission(.microphone) == .microphone)
    }

    @Test("unmapped bits and unsupported combinations cannot hide behind a mapped permission")
    func unknownBitsAreNotDropped() {
        #expect(CefEngineTab.mapPermission([.camera, .midi]) == .other)
        #expect(CefEngineTab.mapPermission([.camera, .microphone, .other]) == .other)
        #expect(CefEngineTab.mapPermission([.geolocation, .notifications]) == .other)
        #expect(CefEngineTab.mapPermission([]) == .other)
    }
}
