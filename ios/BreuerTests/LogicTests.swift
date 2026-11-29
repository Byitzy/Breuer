#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import Breuer

final class LogicTests: XCTestCase {
    func testOTPSanitising() {
        XCTAssertEqual(InputRules.sanitizeOTP(" 12-34 56 78"), "123456")
        XCTAssertEqual(InputRules.sanitizeOTP("abc"), "")
    }

    func testInviteCodeSanitising() {
        XCTAssertEqual(InputRules.sanitizeInviteCode("abcd-2345"), "ABCD2345")
        XCTAssertEqual(InputRules.sanitizeInviteCode("abcd 2345 xyz"), "ABCD2345")
        XCTAssertEqual(InputRules.sanitizeInviteCode("אבג12"), "12")
    }

    func testEmailPlausibility() {
        XCTAssertTrue(InputRules.isPlausibleEmail("bubbe@example.com"))
        XCTAssertTrue(InputRules.isPlausibleEmail("  zeide@example.co.il "))
        XCTAssertFalse(InputRules.isPlausibleEmail("not-an-email"))
        XCTAssertFalse(InputRules.isPlausibleEmail("@example.com"))
        XCTAssertFalse(InputRules.isPlausibleEmail("a@b"))
    }

    func testImageFitting() {
        XCTAssertEqual(ImageSizing.fittedSize(for: CGSize(width: 4032, height: 3024)), CGSize(width: 2048, height: 1536))
        XCTAssertEqual(ImageSizing.fittedSize(for: CGSize(width: 3000, height: 4000)), CGSize(width: 1536, height: 2048))
        XCTAssertEqual(ImageSizing.fittedSize(for: CGSize(width: 800, height: 600)), CGSize(width: 800, height: 600))
    }

    func testPostImagePath() {
        let family = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        let image = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        XCTAssertEqual(
            ImageSizing.postImagePath(familyId: family, imageId: image),
            "6f9619ff-8b86-d011-b42d-00c04fc964ff/posts/11111111-2222-3333-4444-555555555555.jpg"
        )
    }

    func testFamilySelection() {
        let a = Membership(role: .admin, family: Family(id: UUID(), name: "A", createdBy: nil, createdAt: Date()))
        let b = Membership(role: .child, family: Family(id: UUID(), name: "B", createdBy: nil, createdAt: Date()))
        XCTAssertEqual(FamilySelection.resolve(stored: b.family.id.uuidString, memberships: [a, b]), b.family.id)
        XCTAssertEqual(FamilySelection.resolve(stored: UUID().uuidString, memberships: [a, b]), a.family.id)
        XCTAssertEqual(FamilySelection.resolve(stored: nil, memberships: [a, b]), a.family.id)
        XCTAssertNil(FamilySelection.resolve(stored: nil, memberships: []))
    }

    func testAppConfigParsing() {
        XCTAssertNotNil(AppConfig(urlString: "https://abc.supabase.co", anonKey: "key"))
        XCTAssertNil(AppConfig(urlString: "", anonKey: "key"))
        XCTAssertNil(AppConfig(urlString: "https:", anonKey: "key")) // xcconfig `//` comment gotcha
        XCTAssertNil(AppConfig(urlString: "$(SUPABASE_URL)", anonKey: "key"))
        XCTAssertNil(AppConfig(urlString: "https://your-project-ref.supabase.co", anonKey: "your-publishable-anon-key"))
    }

    func testModelDecodingFromPostgrestJSON() throws {
        let json = """
        {"id":"11111111-2222-3333-4444-555555555555","family_id":"6f9619ff-8b86-d011-b42d-00c04fc964ff",
         "title":"Chanukah party","description":"","location":"Bubbe's","starts_at":"2026-12-05T18:00:00+00:00",
         "ends_at":null,"all_day":false,"created_by":null,"created_at":"2026-11-29T10:00:00+00:00"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            if let date = ISO8601DateFormatter().date(from: string) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: string))
        }
        let event = try decoder.decode(FamilyEvent.self, from: Data(json.utf8))
        XCTAssertEqual(event.title, "Chanukah party")
        XCTAssertEqual(event.location, "Bubbe's")
        XCTAssertNil(event.endsAt)
        XCTAssertFalse(event.allDay)
    }
}
