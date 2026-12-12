import Foundation
import Testing
@testable import OffloadCore

private let projectFolder = URL(fileURLWithPath: "/Projects/Mix", isDirectory: true)

private func projectEntry(_ path: String, in folder: URL = projectFolder, identity: String? = nil,
                          size: Int64 = 100, modified: Date = .distantPast) -> Entry {
    let file = folder.appendingPathComponent(path, isDirectory: false)
    return Entry(url: file, size: size, allocated: 4096, modified: modified, created: nil, accessed: nil,
                 category: path.hasSuffix(".wav") ? "Audio" : "DAW sessions", type: "",
                 project: folder.path, identity: identity ?? path)
}

@Test func projectDependencyNearbyFilesAreNotDeclarations() throws {
    let project = UUID(), generation = UUID()
    let review = try ProjectDependencyReview(projectID: project, generation: generation, folder: projectFolder,
        entries: [projectEntry("Mix.flp"), projectEntry("Samples/Bass.wav")], declarations: [])
    #expect(review.projectID == project && review.generation == generation)
    #expect(review.declared.isEmpty)
    #expect(review.nearby.map(\.reference) == [.relativePath("Mix.flp"), .relativePath("Samples/Bass.wav")])
    #expect(review.nearby.allSatisfy { $0.source == .indexedNearby && $0.resolution == .indexedOnly })
}

@Test func projectDependencyNameMatchesDoNotReplaceExactReferences() throws {
    let first = projectEntry("A/Kick.wav", identity: "same")
    let second = projectEntry("B/Kick.wav", identity: "same")
    let review = try ProjectDependencyReview(projectID: UUID(), generation: UUID(), folder: projectFolder,
        entries: [projectEntry("Mix.als"), second, first, first, projectEntry("Snare.wav")],
        declarations: [.fileName("Kick.wav"), .relativePath("A/Kick.wav"), .fileName("Snare.wav"),
                       .externalLibrary("Samples"), .plugin("Unavailable instrument")])
    #expect(review.nearby.count == 4)
    #expect(review.declared.allSatisfy { $0.source == .declaredByUser })
    #expect(review.declared.map(\.resolution) == [.ambiguous, .present, .unverified, .outsideScope, .unverified])
    #expect(review.unresolved.count == 4)
}

@Test func projectDependencyMissingNeedsBothCoverageAndExactEvidence() throws {
    let package = projectFolder.appendingPathComponent("Mix.logicx", isDirectory: true)
    let sample = "Media/Audio Files/Lead.wav"
    for coverage: ScanCoverage.Status in [.withinPolicy, .accessGaps, .unknown] {
        let review = try ProjectDependencyReview(projectID: UUID(), generation: UUID(), folder: package,
            entries: [projectEntry("Media/Audio Files/Pad.wav", in: package)],
            declarations: [.relativePath(sample), .relativePath("Denied.wav"), .relativePath("Omitted.wav")],
            coverage: coverage, pathChecks: [sample: .confirmedAbsent, "Denied.wav": .inaccessible])
        let expected: ProjectDependency.Resolution = coverage == .withinPolicy ? .missing : .unverified
        #expect(review.declared.map(\.resolution) == [expected, .inaccessible, .unverified])
    }
}

@Test func projectDependencyRejectsOtherFoldersAndEscapingPaths() throws {
    let sibling = URL(fileURLWithPath: "/Projects/Mixes", isDirectory: true)
    let paths = ["../Mixes/Sample.wav", "/Volumes/SSD/Sample.wav", "A/../Sample.wav", "~/Sample.wav",
                 "file:///Samples/Lead.wav", "A//Sample.wav", "C:\\Audio\\Sample.wav", ""]
    let review = try ProjectDependencyReview(projectID: UUID(), generation: UUID(), folder: projectFolder,
        entries: [projectEntry("Sample.wav", in: sibling)],
        declarations: paths.map { .relativePath($0) } + [.relativePath("Sample.wav")], coverage: .withinPolicy)
    #expect(review.nearby.isEmpty)
    #expect(review.declared.dropLast().allSatisfy { $0.resolution == .outsideScope })
    #expect(review.declared.last?.resolution == .unverified)
}

@Test func projectDependencyChangesAreBoundToProjectAndScan() throws {
    let project = UUID(), generation = UUID()
    let refs: [ProjectDependency.Reference] = [.relativePath("Lead.wav")]
    let first = try ProjectDependencyReview(projectID: project, generation: generation, folder: projectFolder,
        entries: [projectEntry("Lead.wav")], declarations: refs)
    #expect(first.declared.first?.resolution == .present)
    for file in [projectEntry("Lead.wav", identity: "replacement"), projectEntry("Lead.wav", size: 101),
                 projectEntry("Lead.wav", modified: .distantFuture)] {
        let next = try ProjectDependencyReview(projectID: project, generation: UUID(), folder: projectFolder,
            entries: [file], declarations: refs, baseline: first)
        #expect(next.generation != generation)
        #expect(next.unresolved.first?.resolution == .changed)
        let other = try ProjectDependencyReview(projectID: UUID(), generation: UUID(), folder: projectFolder,
            entries: [file], declarations: refs, baseline: first)
        #expect(other.declared.first?.resolution == .present)
    }
}

@Test func projectDependencyContradictoryEvidenceCannotConfirmPresence() throws {
    let first = projectEntry("One.wav"), second = projectEntry("One.wav", identity: "replacement")
    let review = try ProjectDependencyReview(projectID: UUID(), generation: UUID(), folder: projectFolder,
        entries: [first, second, projectEntry("Two.wav")],
        declarations: [.relativePath("One.wav"), .relativePath("Two.wav")], coverage: .withinPolicy,
        pathChecks: ["Two.wav": .confirmedAbsent])
    #expect(review.declared.map(\.resolution) == [.ambiguous, .unverified])
}

@Test func projectDependencyConflictingBaselineNeverChoosesAnArbitraryFile() throws {
    let project = UUID(), first = projectEntry("Loop.wav"), second = projectEntry("Loop.wav", size: 200)
    let refs: [ProjectDependency.Reference] = [.relativePath("Loop.wav")]
    for order in [[first, second], [second, first]] {
        let baseline = try ProjectDependencyReview(projectID: project, generation: UUID(), folder: projectFolder,
            entries: order, declarations: refs)
        let next = try ProjectDependencyReview(projectID: project, generation: UUID(), folder: projectFolder,
            entries: [first], declarations: refs, baseline: baseline)
        #expect(baseline.declared.first?.resolution == .ambiguous)
        #expect(next.declared.first?.resolution == .present)
    }
}