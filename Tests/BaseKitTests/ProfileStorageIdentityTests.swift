import BaseKit
import EngineBridge
import Foundation
import Testing

@Suite("Profile permission identities survive persistence")
struct ProfileStorageIdentityTests {
    @Test("separate profiles with the same name have independent durable identities")
    func storageIdentityIsIndependentOfName() throws {
        var first = Profile(name: "Personal")
        let second = Profile(name: "Personal")
        #expect(first.storageID != second.storageID)
        let original = first.storageID
        first.name = "Renamed personal"
        let restored = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(first))
        #expect(restored.storageID == original)
        #expect(restored == first)
    }

    @Test("older profiles get a deterministic migration identity before engine IDs are reminted")
    func legacyProfileDecodeIsStable() throws {
        let old = Data(#"{"id":{"rawValue":"pf_saved"},"name":"Default","isIncognito":false,"isAgentProfile":false}"#.utf8)
        let first = try JSONDecoder().decode(Profile.self, from: old)
        let again = try JSONDecoder().decode(Profile.self, from: old)
        #expect(first.storageID == "legacy:pf_saved")
        #expect(again.storageID == first.storageID)
        #expect(try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(first)).storageID == first.storageID)
    }
}
