import Foundation
import XCTest
@testable import Louppe

/// Names macOS lists but can't open, on a real FAT image: a Windows program
/// can store a name with an unpaired UTF-16 surrogate.
@MainActor
final class UndecodableFolderNameTests: XCTestCase {
    // MARK: XMP matching beside such an entry

    /// Organize, Rename, Export XMP and recovery all match packets by listing
    /// a folder; one undecodable name in it used to fail every one of them.
    func testXMPMatchingAndRenamePlansWorkBesideUndecodableNames() async throws {
        let (images, card) = try fatCard(named: "XMP") { card in
            try FileManager.default.createDirectory(at: card.appendingPathComponent("Trip#photos"),
                                                    withIntermediateDirectories: false)
            for name in ["A.NEF", "B.NEF", "Lost#photo.NEF"] {
                try Data(name.utf8).write(to: card.appendingPathComponent(name))
            }
            try Data("edits".utf8).write(to: card.appendingPathComponent("A.xmp"))
        }
        defer { images.cleanUp() }
        XCTAssertEqual(try undecodableNames(in: card), 2, "fixture: a folder and a file")
        let a = card.appendingPathComponent("A.NEF"), b = card.appendingPathComponent("B.NEF")
        let metadata = XMPPublicationMetadata(decision: .yes, stars: .five, colorLabel: .red, profile: .universal)
        let members = try [a, b].map {
            try XMPStemFamilyMember(mediaURL: $0, metadata: metadata,
                                    scannedIdentity: FileOperationJournal.captureIdentity(at: $0))
        }
        let families = try XMPSidecarResolver.resolve(members: members)
        XCTAssertEqual(families.map(\.disposition), [.publish, .publish])
        XCTAssertNoThrow(try XMPFamilyMembership(members: [members[0]]).validate())
        // Recovery asks this before it may remove a packet.
        XCTAssertTrue(try XMPFamilyMembership.hasPossibleOwners(packet: .init(url: card.appendingPathComponent("A.xmp"))))
        XCTAssertFalse(try XMPFamilyMembership.hasPossibleOwners(packet: .init(url: card.appendingPathComponent("C.xmp"))))

        let items = try [a, b].map { url in
            PhotoItem(primaryFile: PhotoFile(id: url.lastPathComponent, url: url, captureDate: nil, cameraModel: "Sony",
                                             lensModel: nil, fileSize: 5,
                                             scannedIdentity: try FileOperationJournal.captureIdentity(at: url)))
        }
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: card, selectedItems: items, familyContextItems: items,
            configuration: FileRenamingPlanner.sourceConfiguration(metadata: FileRenamingConfiguration(
                parts: [FileRenamingPart(kind: .camera, isEnabled: true)])),
            knownOriginFolderPathBytesByFileID: [:])
        XCTAssertTrue(plan.canExecute, plan.collisions.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(plan.movingFileCount, 3, "both photos and the packet")
    }

    // MARK: Fixtures

    private func fatCard(named name: String, populate: (URL) throws -> Void) throws -> (DisposableImages, URL) {
        let images = try DisposableImages(named: "Undecodable\(name)")
        do {
            return (images, try images.attachFATWithUnpairedSurrogates(name: "LOUPPE\(name)", populate: populate))
        } catch let error as NSError where error.domain == "DisposableImages" {
            images.cleanUp()
            throw XCTSkip("hdiutil unavailable: \(error.localizedDescription)")
        } catch {
            images.cleanUp()
            throw error
        }
    }

    /// Visible directory entries whose name isn't UTF-8.
    private func undecodableNames(in folder: URL) throws -> Int {
        let stream = try XCTUnwrap(opendir(folder.path))
        defer { closedir(stream) }
        var count = 0
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { Array($0.prefix(length)) }
            if name.first != UInt8(ascii: "."), String(bytes: name, encoding: .utf8) == nil { count += 1 }
        }
        return count
    }
}
