import XCTest
@testable import Breuer

final class PermissionsTests: XCTestCase {
    private let me = UUID()
    private let someoneElse = UUID()

    func testOnlyAdultsAndAdminsCreateEvents() {
        XCTAssertTrue(Permissions.canCreateEvents(role: .admin))
        XCTAssertTrue(Permissions.canCreateEvents(role: .adult))
        XCTAssertFalse(Permissions.canCreateEvents(role: .child))
        XCTAssertFalse(Permissions.canCreateEvents(role: nil))
    }

    func testEveryMemberCanPost() {
        for role in MemberRole.allCases {
            XCTAssertTrue(Permissions.canPost(role: role))
        }
        XCTAssertFalse(Permissions.canPost(role: nil))
    }

    func testOnlyAdminsInvite() {
        XCTAssertTrue(Permissions.canInvite(role: .admin))
        XCTAssertFalse(Permissions.canInvite(role: .adult))
        XCTAssertFalse(Permissions.canInvite(role: .child))
    }

    func testPostDeletion() {
        // Author can delete their own post, whatever their role.
        XCTAssertTrue(Permissions.canDeletePost(authorId: me, currentUserId: me, role: .child))
        // Admin can delete anyone's post.
        XCTAssertTrue(Permissions.canDeletePost(authorId: someoneElse, currentUserId: me, role: .admin))
        // Adults and children cannot delete others' posts.
        XCTAssertFalse(Permissions.canDeletePost(authorId: someoneElse, currentUserId: me, role: .adult))
        XCTAssertFalse(Permissions.canDeletePost(authorId: someoneElse, currentUserId: me, role: .child))
        // Signed out: never.
        XCTAssertFalse(Permissions.canDeletePost(authorId: me, currentUserId: nil, role: .admin))
    }

    func testEventDeletion() {
        XCTAssertTrue(Permissions.canDeleteEvent(createdBy: me, currentUserId: me, role: .adult))
        XCTAssertTrue(Permissions.canDeleteEvent(createdBy: someoneElse, currentUserId: me, role: .admin))
        XCTAssertTrue(Permissions.canDeleteEvent(createdBy: nil, currentUserId: me, role: .admin))
        XCTAssertFalse(Permissions.canDeleteEvent(createdBy: someoneElse, currentUserId: me, role: .adult))
        XCTAssertFalse(Permissions.canDeleteEvent(createdBy: nil, currentUserId: me, role: .adult))
    }
}
