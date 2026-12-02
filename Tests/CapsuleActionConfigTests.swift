import Foundation
import Testing
@testable import MoePeekPlus

@Suite struct CapsuleActionConfigTests {
    @Test func defaultsContainAllSixUniqueActionsPerMode() {
        let config = CapsuleActionConfig.default

        let selection = config.actions(for: .selection)
        let screenshot = config.actions(for: .screenshot)

        #expect(selection.count == CapsuleActionKind.allCases.count)
        #expect(Set(selection.map(\.kind)) == Set(CapsuleActionKind.allCases))
        #expect(config.enabledKinds(for: .selection) == [.translate, .explain, .ask, .copy])

        #expect(screenshot.count == CapsuleActionKind.allCases.count)
        #expect(Set(screenshot.map(\.kind)) == Set(CapsuleActionKind.allCases))
        #expect(config.enabledKinds(for: .screenshot) == [.translate, .explain, .ask, .pureOCR])
    }

    @Test func enforcesMinimumOneEnabledActionPerMode() {
        var config = CapsuleActionConfig.default

        // Disable 3 of the 4 enabled selection actions -> allowed
        #expect(config.setEnabled(false, for: .explain, in: .selection) == true)
        #expect(config.setEnabled(false, for: .ask, in: .selection) == true)
        #expect(config.setEnabled(false, for: .copy, in: .selection) == true)
        #expect(config.enabledKinds(for: .selection) == [.translate])
        #expect(config.canDisable(.translate, in: .selection) == false)

        // Attempting to disable the last remaining action must be rejected
        #expect(config.setEnabled(false, for: .translate, in: .selection) == false)
        #expect(config.toggle(.translate, in: .selection) == false)
        #expect(config.isEnabled(.translate, in: .selection) == true)
        #expect(config.enabledKinds(for: .selection) == [.translate])

        // Enabling another action makes the previous one disableable again
        #expect(config.setEnabled(true, for: .search, in: .selection) == true)
        #expect(config.canDisable(.translate, in: .selection) == true)
        #expect(config.setEnabled(false, for: .translate, in: .selection) == true)
        #expect(config.enabledKinds(for: .selection) == [.search])

        // Screenshot mode remains completely unaffected
        #expect(config.enabledKinds(for: .screenshot) == [.translate, .explain, .ask, .pureOCR])
    }

    @Test func reordersViaIndexSetAndSingleIndexWithoutDroppingOrDuplicating() {
        var config = CapsuleActionConfig.default

        // Move index 4 (.explainELI5) to index 0 using SwiftUI onMove semantics
        config.move(in: .selection, fromOffsets: IndexSet(integer: 4), toOffset: 0)
        #expect(config.actions(for: .selection).map(\.kind) == [.explainELI5, .translate, .explain, .ask, .copy, .explainKISS, .search, .pureOCR])

        // Move index 0 (.explainELI5) to end (toOffset: 8)
        config.move(in: .selection, fromOffsets: IndexSet(integer: 0), toOffset: 8)
        #expect(config.actions(for: .selection).map(\.kind) == [.translate, .explain, .ask, .copy, .explainKISS, .search, .pureOCR, .explainELI5])

        // Move multiple indices [1, 2] (.explain, .ask) to end
        config.move(in: .selection, fromOffsets: IndexSet([1, 2]), toOffset: 8)
        #expect(config.actions(for: .selection).map(\.kind) == [.translate, .copy, .explainKISS, .search, .pureOCR, .explainELI5, .explain, .ask])

        // Single-index move helper
        #expect(config.move(in: .screenshot, from: 3, to: 0) == true)
        #expect(config.actions(for: .screenshot).map(\.kind) == [.pureOCR, .translate, .explain, .ask, .explainELI5, .explainKISS, .copy, .search])

        // Out-of-bounds single-index move fails safely without mutating
        let before = config.actions(for: .screenshot)
        #expect(config.move(in: .screenshot, from: 99, to: 0) == false)
        #expect(config.move(in: .screenshot, from: 0, to: -1) == false)
        #expect(config.actions(for: .screenshot) == before)
    }

    @Test func supportsSingleModeAndFullReset() {
        var config = CapsuleActionConfig.default
        config.setEnabled(true, for: .search, in: .selection)
        config.move(in: .selection, from: 4, to: 0)
        config.setEnabled(true, for: .copy, in: .screenshot)
        config.move(in: .screenshot, from: 4, to: 0)

        config.reset(mode: .selection)
        #expect(config.actions(for: .selection) == CapsuleActionConfig.defaultActions(for: .selection))
        #expect(config.actions(for: .screenshot) != CapsuleActionConfig.defaultActions(for: .screenshot))

        config.resetAll()
        #expect(config == CapsuleActionConfig.default)
    }

    @Test func codableRoundTripPreservesOrderAndState() throws {
        var config = CapsuleActionConfig.default
        config.setEnabled(true, for: .search, in: .selection)
        config.setEnabled(false, for: .copy, in: .selection)
        config.move(in: .selection, from: 4, to: 1)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(CapsuleActionConfig.self, from: data)
        #expect(decoded == config)
    }

    @Test func defensiveDecodingNormalizesMissingDuplicatesZeroEnabledAndUnknownKinds() throws {
        let corruptedJSON = """
        {
          "selectionActions": [
            { "kind": "ask", "isEnabled": false },
            { "kind": "ask", "isEnabled": true },
            { "kind": "futureUnknownAction", "isEnabled": true },
            { "kind": "search", "isEnabled": false }
          ],
          "screenshotActions": []
        }
        """

        let decoded = try JSONDecoder().decode(CapsuleActionConfig.self, from: Data(corruptedJSON.utf8))

        // Selection: deduplicated keeping first ("ask"), unknown dropped, missing kinds appended,
        // and because 0 actions were enabled, the first item ("ask") is forcibly enabled as floor.
        let selection = decoded.actions(for: .selection)
        #expect(selection.count == CapsuleActionKind.allCases.count)
        #expect(Set(selection.map(\.kind)) == Set(CapsuleActionKind.allCases))
        #expect(selection.first?.kind == .ask)
        #expect(decoded.enabledKinds(for: .selection) == [.ask])

        // Screenshot: empty array restores full mode defaults.
        #expect(decoded.actions(for: .screenshot) == CapsuleActionConfig.defaultActions(for: .screenshot))
    }
}
