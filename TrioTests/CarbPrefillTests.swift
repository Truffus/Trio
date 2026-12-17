import Foundation
import Testing
@testable import Trio

@Suite("Carb Prefill URL") struct CarbPrefillTests {
    private func grams(_ urlString: String) -> Decimal? {
        guard let url = URL(string: urlString) else {
            Issue.record("Invalid test URL: \(urlString)")
            return nil
        }
        return Treatments.CarbPrefill.grams(from: url)
    }

    // MARK: - Parser

    @Test("Accepts well-formed carb prefill URLs") func acceptsWellFormedURLs() {
        #expect(grams("trio://carbs?value=1") == Decimal(1))
        #expect(grams("trio://carbs?value=250") == Decimal(250))
        #expect(grams("trio://carbs?value=42") == Decimal(42))
        // Rounded to whole grams, like the carb field displays them.
        #expect(grams("trio://carbs?value=42.5") == Decimal(43))
        #expect(grams("trio://carbs?value=42.4") == Decimal(42))
        #expect(grams("trio://carbs?value=249.6") == Decimal(250))
        // Leading zeros are just another integer spelling.
        #expect(grams("trio://carbs?value=007") == Decimal(7))
        #expect(grams("trio://carbs?value=249.5") == Decimal(250))
        // The parser never inspects the scheme, so its spelling does not matter.
        #expect(grams("Trio://carbs?value=7") == Decimal(7))
        #expect(grams("trio://carbs/?value=12") == Decimal(12))
    }

    @Test("Rejects malformed, out-of-range, or foreign URLs") func rejectsEverythingElse() {
        #expect(grams("trio://carbs") == nil)
        #expect(grams("trio://carbs?value=") == nil)
        #expect(grams("trio://carbs?value=0") == nil)
        #expect(grams("trio://carbs?value=0.9") == nil)
        #expect(grams("trio://carbs?value=250.1") == nil)
        #expect(grams("trio://carbs?value=251") == nil)
        #expect(grams("trio://carbs?value=1000") == nil)
        #expect(grams("trio://carbs?value=-5") == nil)
        // German comma decimals and other non-POSIX spellings are not accepted.
        #expect(grams("trio://carbs?value=42,5") == nil)
        #expect(grams("trio://carbs?value=4e1") == nil)
        // Decimal(string:) parses prefixes; the regex must catch this first.
        #expect(grams("trio://carbs?value=42abc") == nil)
        // Trailing newlines: ICU's `$` also matches before one, so the regex uses
        // \A...\z to reject these.
        #expect(grams("trio://carbs?value=42%0A") == nil)
        #expect(grams("trio://carbs?value=42%0D") == nil)
        #expect(grams("trio://carbs?value=%2042") == nil)
        #expect(grams("trio://carbs?value=nan") == nil)
        #expect(grams("trio://carbs?value=0x10") == nil)
        // Exactly one `value` item is required.
        #expect(grams("trio://carbs?value=10&value=20") == nil)
        #expect(grams("trio://carbs?value=10&x=1") == nil)
        #expect(grams("trio://carbs?amount=10") == nil)
        // Foreign hosts and non-empty paths.
        #expect(grams("trio://carb?value=10") == nil)
        #expect(grams("trio://bolus?value=10") == nil)
        #expect(grams("trio://device-select-resp?value=10") == nil)
        #expect(grams("trio://carbs/x?value=10") == nil)
    }

    // MARK: - Prefill model

    @Test("applyPrefill sets only the carb value and the hint flag") func applyPrefillSetsOnlyCarbs() {
        let state = Treatments.StateModel()
        state.applyPrefill(42)
        #expect(state.carbs == 42)
        #expect(state.prefilledCarbs == 42)
        // Nothing else may move: no bolus amount, no macros, no logging flags.
        #expect(state.amount == 0)
        #expect(state.fat == 0)
        #expect(state.protein == 0)
        #expect(!state.externalInsulin)
        #expect(!state.addButtonPressed)
        #expect(!state.isAwaitingDeterminationResult)
    }

    @Test("showsPrefillHint follows the carb field") func showsPrefillHintFollowsCarbs() {
        let state = Treatments.StateModel()
        #expect(!state.showsPrefillHint)
        state.applyPrefill(42)
        #expect(state.showsPrefillHint)
        state.carbs = 50
        #expect(!state.showsPrefillHint)
    }

    @Test("applyPrefillUpdate replaces an untouched prefill") func applyPrefillUpdateReplacesUntouchedPrefill() {
        let state = Treatments.StateModel()
        state.applyPrefill(42)
        state.insulinCalculated = 3.5 // the recommendation computed for 42 g
        #expect(state.applyPrefillUpdate(60))
        // The old recommendation must not stay copyable until the new one is
        // calculated ("Use recommended bolus" is disabled at 0).
        #expect(state.insulinCalculated == 0)
        #expect(state.carbs == 60)
        #expect(state.prefilledCarbs == 60)
        #expect(state.showsPrefillHint)
        // Still prefill only: nothing else may move.
        #expect(state.amount == 0)
        #expect(!state.externalInsulin)
        #expect(!state.addButtonPressed)
    }

    @Test("applyPrefillUpdate does nothing once the prefill was touched") func applyPrefillUpdateGuards() {
        // The user typed their own carbs: the hint is gone.
        let typed = Treatments.StateModel()
        typed.applyPrefill(42)
        typed.carbs = 50
        #expect(!typed.applyPrefillUpdate(60))
        #expect(typed.carbs == 50)
        #expect(typed.prefilledCarbs == 42)

        // A bolus amount was entered.
        let bolus = Treatments.StateModel()
        bolus.applyPrefill(42)
        bolus.amount = 2.5
        #expect(!bolus.applyPrefillUpdate(60))
        #expect(bolus.carbs == 42)
        #expect(bolus.amount == 2.5)

        // The sheet is waiting for a determination result.
        let awaiting = Treatments.StateModel()
        awaiting.applyPrefill(42)
        awaiting.isAwaitingDeterminationResult = true
        #expect(!awaiting.applyPrefillUpdate(60))
        #expect(awaiting.carbs == 42)

        // The sheet is mid-save.
        let saving = Treatments.StateModel()
        saving.applyPrefill(42)
        saving.addButtonPressed = true
        #expect(!saving.applyPrefillUpdate(60))
        #expect(saving.carbs == 42)

        // No prefill at all: the sheet was opened via the "+" button.
        let plain = Treatments.StateModel()
        plain.carbs = 10
        #expect(!plain.applyPrefillUpdate(60))
        #expect(plain.carbs == 10)
        #expect(plain.prefilledCarbs == nil)
    }

    // MARK: - Routing decision

    private func action(
        _ urlString: String,
        modal: Screen?,
        secondaryModal: Any? = nil,
        otherSheetPresented: Bool
    ) -> Treatments.CarbPrefill.Action {
        guard let url = URL(string: urlString) else {
            Issue.record("Invalid test URL: \(urlString)")
            return .ignore
        }
        return Treatments.CarbPrefill.action(
            for: url,
            modal: modal,
            secondaryModal: secondaryModal,
            otherSheetPresented: otherSheetPresented
        )
    }

    @Test("Routing ignores invalid or out-of-range URLs") func routingIgnoresInvalidURLs() {
        #expect(action("trio://carbs?value=abc", modal: nil, otherSheetPresented: false) == .ignore)
        #expect(action("trio://carbs?value=0", modal: nil, otherSheetPresented: false) == .ignore)
        #expect(action("trio://carbs?value=251", modal: nil, otherSheetPresented: false) == .ignore)
        #expect(action("trio://bolus?value=10", modal: nil, otherSheetPresented: false) == .ignore)
    }

    @Test("Routing opens the treatments sheet when no modal is shown") func routingOpensSheet() {
        #expect(action("trio://carbs?value=42", modal: nil, otherSheetPresented: false) == .open(42))
    }

    @Test("Routing updates an already-open treatments sheet") func routingUpdatesOpenSheet() {
        // Both a prefilled and a plain sheet count as "the treatments sheet".
        #expect(
            action("trio://carbs?value=42", modal: .treatmentView(prefillCarbs: 10), otherSheetPresented: false) ==
                .updateOpenSheet(42)
        )
        #expect(action("trio://carbs?value=42", modal: .treatmentView(), otherSheetPresented: false) == .updateOpenSheet(42))
    }

    @Test("Routing ignores other modals and any secondary modal") func routingIgnoresOccupiedScreens() {
        #expect(action("trio://carbs?value=42", modal: .settings, otherSheetPresented: false) == .ignore)
        #expect(action("trio://carbs?value=42", modal: .history, otherSheetPresented: false) == .ignore)
        // Any non-nil secondary modal value means the screen is occupied.
        #expect(action("trio://carbs?value=42", modal: nil, secondaryModal: Date(), otherSheetPresented: false) == .ignore)
        #expect(
            action("trio://carbs?value=42", modal: .treatmentView(), secondaryModal: Date(), otherSheetPresented: false) ==
                .ignore
        )
    }

    @Test("Routing ignores the URL while a sheet outside the router is presented") func routingIgnoresForeignSheets() {
        // A local sheet inside a feature view (e.g. Home's Quick-Pick) is invisible
        // to the router: SwiftUI cannot present the treatments sheet over it.
        #expect(action("trio://carbs?value=42", modal: nil, otherSheetPresented: true) == .ignore)
        // The router's own treatments sheet is presented over the root too, so the
        // grams update that open sheet instead of being ignored.
        #expect(action("trio://carbs?value=42", modal: .treatmentView(), otherSheetPresented: true) == .updateOpenSheet(42))
    }

    // MARK: - Screen

    @Test("Treatment screen ids distinguish a prefilled from a plain sheet") func screenIds() {
        #expect(Screen.treatmentView().id != Screen.treatmentView(prefillCarbs: 42).id)
        // Home's "+" must still deduplicate against an already-open plain sheet.
        #expect(Screen.treatmentView().id == Screen.treatmentView().id)
    }
}

@Suite("Return to the KH app") struct KHAppReturnTests {
    private let accepted = Date(timeIntervalSince1970: 1_800_000_000)

    /// Everything confirmed, two seconds after the acceptance; each test spoils one fact.
    private func opens(after seconds: TimeInterval = 2, _ spoil: (inout Treatments.KHAppReturn.Facts) -> Void = { _ in
    }) -> Bool {
        var facts = Treatments.KHAppReturn.Facts(
            cameFromPrefill: true, hasReturned: false, carbsEntered: true, carbsStored: true,
            confirmedAt: accepted, cancelStarted: false, alertShown: false, screenIsFree: true, appIsActive: true
        )
        spoil(&facts)
        return Treatments.KHAppReturn.shouldOpen(facts, now: accepted.addingTimeInterval(seconds))
    }

    @Test("Opens when the whole treatment is confirmed") func opensWhenConfirmed() {
        #expect(opens())
    }

    @Test("The URL carries no data") func urlIsFixed() {
        #expect(Treatments.KHAppReturn.url.absoluteString == "khcalc://trio-fertig")
    }

    @Test("Stays in Trio when any single fact is missing") func staysOtherwise() {
        #expect(!opens { $0.cameFromPrefill = false })
        #expect(!opens { $0.hasReturned = true })
        #expect(!opens { $0.carbsEntered = false })
        #expect(!opens { $0.carbsStored = false })
        #expect(!opens { $0.confirmedAt = nil })
        #expect(!opens { $0.cancelStarted = true })
        #expect(!opens { $0.alertShown = true })
        #expect(!opens { $0.screenIsFree = false })
        #expect(!opens { $0.appIsActive = false })
    }

    @Test("Stays in Trio more than 10 s after the acceptance") func staysWhenLate() {
        #expect(opens(after: 0))
        #expect(opens(after: 10))
        #expect(!opens(after: 10.1))
        // A clock set back is no proof of a recent acceptance.
        #expect(!opens(after: -1))
    }

    @Test("An accepted bolus does not confirm the next treatment of the same sheet") func secondTreatmentStartsUnconfirmed() {
        var treatment = Treatments.KHAppReturn.Treatment()
        let first = treatment.id
        treatment.confirm(first, at: accepted)
        treatment.cancelStarted = true
        #expect(treatment.confirmedAt == accepted)

        // The button again: this bolus is refused, so nothing confirms it.
        treatment = Treatments.KHAppReturn.Treatment()
        #expect(treatment.confirmedAt == nil)
        #expect(!treatment.cancelStarted)
        #expect(!opens { $0.confirmedAt = treatment.confirmedAt })

        // A late report of the first one changes nothing.
        treatment.confirm(first, at: accepted)
        #expect(treatment.confirmedAt == nil)
        treatment.confirm(treatment.id, at: accepted)
        #expect(opens { $0.confirmedAt = treatment.confirmedAt })
    }
}
