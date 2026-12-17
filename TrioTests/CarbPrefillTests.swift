import Combine
import CoreData
import Foundation
import LoopKit
import LoopKitUI
import Swinject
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

    @Test("Routing waits for other modals and any secondary modal") func routingWaitsForOccupiedScreens() {
        #expect(action("trio://carbs?value=42", modal: .settings, otherSheetPresented: false) == .wait)
        #expect(action("trio://carbs?value=42", modal: .history, otherSheetPresented: false) == .wait)
        // Any non-nil secondary modal value means the screen is occupied.
        #expect(action("trio://carbs?value=42", modal: nil, secondaryModal: Date(), otherSheetPresented: false) == .wait)
        #expect(
            action("trio://carbs?value=42", modal: .treatmentView(), secondaryModal: Date(), otherSheetPresented: false) ==
                .wait
        )
    }

    @Test("Routing waits while a sheet outside the router is presented") func routingWaitsForForeignSheets() {
        // A local sheet inside a feature view (e.g. Home's Quick-Pick) is invisible
        // to the router: SwiftUI cannot present the treatments sheet over it.
        #expect(action("trio://carbs?value=42", modal: nil, otherSheetPresented: true) == .wait)
        // The router's own treatments sheet is presented over the root too, so the
        // grams update that open sheet instead of waiting.
        #expect(action("trio://carbs?value=42", modal: .treatmentView(), otherSheetPresented: true) == .updateOpenSheet(42))
    }

    // MARK: - Screen

    @Test("Treatment screen ids distinguish a prefilled from a plain sheet") func screenIds() {
        #expect(Screen.treatmentView().id != Screen.treatmentView(prefillCarbs: 42).id)
        // Home's "+" must still deduplicate against an already-open plain sheet.
        #expect(Screen.treatmentView().id == Screen.treatmentView().id)
    }
}

@Suite("Carb Prefill: a value that is not taken over") struct CarbPrefillRejectionTests {
    private typealias Rejection = Treatments.CarbPrefill.Rejection

    private func sheet(_ change: (Treatments.StateModel) -> Void = { _ in }) -> Treatments.StateModel {
        let state = Treatments.StateModel()
        state.applyPrefill(30)
        change(state)
        return state
    }

    @Test("The button was pressed: told, nothing changes") func afterThePress() {
        let state = sheet { $0.addButtonPressed = true }
        #expect(!state.applyPrefillUpdate(45))
        #expect(state.rejectedPrefill == Rejection(grams: 45, isSent: true))
        #expect(state.carbs == 30 && state.prefilledCarbs == 30 && state.addButtonPressed)
        // Even the same number: it may be a new meal.
        #expect(!state.applyPrefillUpdate(30))
        #expect(state.rejectedPrefill == Rejection(grams: 30, isSent: true))
    }

    @Test("Carbs edited or a bolus typed: told, nothing changes") func somethingEntered() {
        let edited = sheet { $0.carbs = 31 }
        #expect(!edited.applyPrefillUpdate(45))
        #expect(edited.rejectedPrefill == Rejection(grams: 45, isSent: false))
        #expect(edited.carbs == 31)

        let bolus = sheet { $0.amount = 2 }
        #expect(!bolus.applyPrefillUpdate(45))
        #expect(bolus.rejectedPrefill == Rejection(grams: 45, isSent: false))
        #expect(bolus.carbs == 30 && bolus.amount == 2)
    }

    @Test("The same value as the untouched proposal says nothing") func sameValue() {
        let state = sheet()
        #expect(state.applyPrefillUpdate(30))
        #expect(state.rejectedPrefill == nil)
        let bolus = sheet { $0.amount = 2 }
        #expect(!bolus.applyPrefillUpdate(30))
        #expect(bolus.rejectedPrefill == nil)
    }

    @Test("A further value replaces the number") func secondURL() {
        let state = sheet { $0.carbs = 31 }
        _ = state.applyPrefillUpdate(45)
        _ = state.applyPrefillUpdate(50)
        #expect(state.rejectedPrefill == Rejection(grams: 50, isSent: false))
    }
}

@Suite("Carb Prefill: a URL that came too early") struct CarbPrefillWaitingTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let meal = URL(string: "trio://carbs?value=45")!

    @Test("Handed out exactly once, at most 60 s old") func onceAndFresh() {
        var waiting = Treatments.CarbPrefill.Waiting()
        #expect(waiting.take(now: start) == nil)
        waiting.keep(meal, at: start)
        #expect(waiting.take(now: start.addingTimeInterval(60)) == meal)
        #expect(waiting.take(now: start.addingTimeInterval(60)) == nil)

        waiting.keep(meal, at: start)
        #expect(waiting.take(now: start.addingTimeInterval(60.1)) == nil)
        // Too old is gone for good, also when the clock is set back.
        #expect(waiting.take(now: start) == nil)
        waiting.keep(meal, at: start)
        #expect(waiting.take(now: start.addingTimeInterval(-1)) == nil)
    }

    @Test("The newest one wins, other URLs change nothing") func newestWins() throws {
        var waiting = Treatments.CarbPrefill.Waiting()
        let newer = try #require(URL(string: "trio://carbs?value=52"))
        waiting.keep(meal, at: start)
        waiting.keep(newer, at: start.addingTimeInterval(5))
        waiting.keep(try #require(URL(string: "trio://device-select-resp?x=1")), at: start.addingTimeInterval(6))
        #expect(waiting.take(now: start.addingTimeInterval(64)) == newer)
    }

    @Test("A URL used at once clears the kept one, so it cannot come back later", arguments: [
        Treatments.CarbPrefill.Action.open(52), .updateOpenSheet(52)
    ]) func usedAtOnce(action: Treatments.CarbPrefill.Action) throws {
        var waiting = Treatments.CarbPrefill.Waiting()
        let newer = try #require(URL(string: "trio://carbs?value=52"))
        waiting.keep(meal, at: start)
        waiting.arrived(newer, action: action, at: start)
        #expect(waiting.next(now: start) == nil)
    }

    @Test("A URL that has to wait replaces the kept one, an invalid one does not") func arrivedWhileCovered() throws {
        var waiting = Treatments.CarbPrefill.Waiting()
        let newer = try #require(URL(string: "trio://carbs?value=52"))
        waiting.keep(meal, at: start)
        waiting.arrived(try #require(URL(string: "trio://carbs?value=abc")), action: .ignore, at: start)
        #expect(waiting.next(now: start) == meal)
        waiting.arrived(newer, action: .wait, at: start.addingTimeInterval(30))
        // Looking does not use it up; the minute counts from its own arrival.
        #expect(waiting.next(now: start.addingTimeInterval(90)) == newer)
        #expect(waiting.next(now: start.addingTimeInterval(91)) == nil)
    }

    @Test("One step: uses only in front and on a free screen, ends after 60 s") func steps() {
        var waiting = Treatments.CarbPrefill.Waiting()
        func step(
            after seconds: TimeInterval = 5, active: Bool = true, _ action: Treatments.CarbPrefill.Action = .open(45)
        ) -> Treatments.CarbPrefill.Waiting.Step {
            waiting.step(now: start.addingTimeInterval(seconds), appIsActive: active) { _ in action }
        }
        #expect(step() == .end)
        waiting.keep(meal, at: start)
        #expect(step() == .use)
        #expect(step(.updateOpenSheet(45)) == .use)
        #expect(step(.wait) == .wait)
        #expect(step(active: false) == .wait)
        #expect(step(after: 60) == .use)
        #expect(step(after: 61) == .end)
        #expect(step(after: 61, active: false) == .end)
    }

    @Test("A URL used directly ends the waiting of the kept one") func directUseEndsWaiting() throws {
        var waiting = Treatments.CarbPrefill.Waiting()
        waiting.keep(meal, at: start)
        waiting.arrived(try #require(URL(string: "trio://carbs?value=52")), action: .open(52), at: start)
        #expect(waiting.step(now: start, appIsActive: true) { _ in .open(45) } == .end)
        // It did not become too old, so nothing is logged as dropped.
        #expect(waiting.dropExpired(now: start.addingTimeInterval(61)) == nil)
    }

    @Test("Dropped once after 60 s, never before") func droppedOnce() {
        var waiting = Treatments.CarbPrefill.Waiting()
        waiting.keep(meal, at: start)
        #expect(waiting.dropExpired(now: start.addingTimeInterval(60)) == nil)
        #expect(waiting.next(now: start.addingTimeInterval(60)) == meal)
        #expect(waiting.dropExpired(now: start.addingTimeInterval(61)) == meal)
        #expect(waiting.dropExpired(now: start.addingTimeInterval(61)) == nil)
    }

    @Test("Forgotten when onboarding comes") func forgotten() {
        var waiting = Treatments.CarbPrefill.Waiting()
        waiting.keep(meal, at: start)
        waiting.forget()
        #expect(waiting.take(now: start) == nil)
    }
}

@Suite("Carb Prefill: carbs that are saved already") @MainActor struct CarbPrefillSavedEarlierTests {
    private let stack: CoreDataStack
    private let state = Treatments.StateModel()
    private let now = Date()

    init() async throws {
        let stack = try await CoreDataStack.createForTests()
        self.stack = stack
        state.khAppReturnDevice.makeContext = { stack.newTaskContext() }
    }

    private func save(_ carbs: Double, minutesAgo: Double, isFPU: Bool = false) async throws {
        let context = stack.newTaskContext()
        let date = now.addingTimeInterval(-minutesAgo * 60)
        try await context.perform {
            let entry = CarbEntryStored(context: context)
            entry.id = UUID()
            entry.carbs = carbs
            entry.date = date
            entry.isFPU = isFPU
            try context.save()
        }
    }

    private func look(_ grams: Decimal = 45) async -> Date? {
        state.applyPrefill(grams)
        await state.lookForSavedCarbs()
        return state.savedEarlier?.date
    }

    private func isNear(_ date: Date?, minutesAgo: Double) -> Bool {
        guard let date else { return false }
        return abs(date.timeIntervalSince(now) + minutesAgo * 60) < 1
    }

    @Test("Found up to 90 minutes before and after; the nearest one counts") func found() async throws {
        #expect(await look() == nil)
        try await save(45, minutesAgo: 92)
        try await save(45, minutesAgo: -92)
        #expect(await look() == nil)
        try await save(45, minutesAgo: 88)
        #expect(isNear(await look(), minutesAgo: 88))
        // A meal planned for later, as after a moved time.
        try await save(45, minutesAgo: -20)
        #expect(isNear(await look(), minutesAgo: -20))
        try await save(45, minutesAgo: 15)
        #expect(isNear(await look(), minutesAgo: 15))
        // Nothing else in the sheet changes.
        #expect(state.carbs == 45)
        #expect(state.amount == 0)
    }

    @Test("Other grams and the equivalents of fat and protein do not count") func others() async throws {
        try await save(44, minutesAgo: 2)
        try await save(45, minutesAgo: 2, isFPU: true)
        #expect(await look() == nil)
        // A new value takes the word of the old one away.
        #expect(await look(44) != nil)
        #expect(await look(45) == nil)
    }

    @Test("Nothing for carbs typed in Trio") func withoutPrefill() async throws {
        try await save(45, minutesAgo: 2)
        state.carbs = 45
        await state.lookForSavedCarbs()
        #expect(state.savedEarlier == nil)
    }
}

@Suite("Return to the KH app") struct KHAppReturnTests {
    private typealias Facts = Treatments.KHAppReturn.Facts
    private typealias Entries = Treatments.KHAppReturn.StoredEntries
    private let confirmed = Date(timeIntervalSince1970: 1_800_000_000)

    /// Everything confirmed two seconds ago; each test spoils one fact.
    private func opens(after seconds: TimeInterval = 2, _ spoil: (inout Facts) -> Void = { _ in }) -> Bool {
        var facts = Facts(
            hasReturned: false, entriesStored: true, confirmedAt: confirmed, cancelRequested: false,
            alertShown: false, screenIsFree: true, appIsActive: true
        )
        spoil(&facts)
        return Treatments.KHAppReturn.shouldOpen(facts, now: confirmed.addingTimeInterval(seconds))
    }

    @Test("Opens when the whole treatment is confirmed") func opensWhenConfirmed() {
        #expect(opens())
    }

    @Test("The URL carries no data") func urlIsFixed() {
        #expect(Treatments.KHAppReturn.url.absoluteString == "khcalc://trio-fertig")
    }

    @Test("Stays in Trio when any single fact is missing") func staysOtherwise() {
        #expect(!opens { $0.hasReturned = true })
        #expect(!opens { $0.entriesStored = false })
        #expect(!opens { $0.confirmedAt = nil })
        #expect(!opens { $0.cancelRequested = true })
        #expect(!opens { $0.alertShown = true })
        #expect(!opens { $0.screenIsFree = false })
        #expect(!opens { $0.appIsActive = false })
    }

    @Test("Stays in Trio when it comes too late") func staysWhenLate() {
        #expect(opens(after: 0))
        #expect(opens(after: 10))
        #expect(!opens(after: 10.1))
        // A clock set back is no proof of a recent acceptance.
        #expect(!opens(after: -1))
    }

    @Test("Exactly one new entry of each entered kind counts as stored") func storedEntries() {
        let before = Entries(carbs: 1, externalInsulin: 2, carbEquivalents: 0)
        func stored(_ after: Entries, external: Bool = false, fatOrProtein: Bool = false) -> Bool {
            after.holdsPress(since: before, externalInsulin: external, fatOrProtein: fatOrProtein)
        }
        #expect(stored(Entries(carbs: 2, externalInsulin: 2, carbEquivalents: 0)))
        #expect(!stored(Entries(carbs: 1, externalInsulin: 2, carbEquivalents: 0)))
        #expect(!stored(Entries(carbs: 3, externalInsulin: 2, carbEquivalents: 0)))
        #expect(!stored(Entries(carbs: 2, externalInsulin: 2, carbEquivalents: 0), external: true))
        #expect(stored(Entries(carbs: 2, externalInsulin: 3, carbEquivalents: 0), external: true))
        #expect(!stored(Entries(carbs: 2, externalInsulin: 4, carbEquivalents: 0), external: true))
        #expect(!stored(Entries(carbs: 2, externalInsulin: 2, carbEquivalents: 0), fatOrProtein: true))
        #expect(stored(Entries(carbs: 2, externalInsulin: 2, carbEquivalents: 2), fatOrProtein: true))
    }
}

// MARK: - The wiring in the state model

/// The real state model, storages and an SQLite store; the pump, the unlocking and
/// the phone are stand-ins.
@Suite("Return to the KH app: treatments", .serialized, .timeLimit(.minutes(2)))
@MainActor struct KHAppReturnWiringTests {
    private let stack: CoreDataStack
    private let state = Treatments.StateModel()
    private let aps = FakeAPSManager()
    private let phone = FakePhone()
    private let scheduler: TrioModalAlertScheduler

    init() async throws {
        let stack = try await CoreDataStack.createForTests()
        self.stack = stack
        let resolver = Assembler([
            StorageAssembly(), ServiceAssembly(), APSAssembly(), NetworkAssembly(), UIAssembly(),
            SecurityAssembly(), TestAssembly(testContext: stack.newTaskContext())
        ]).resolver
        // Set before the resolver: an injected property keeps what it already has.
        state.apsManager = aps
        state.unlockmanager = FakeUnlock()
        state.resolver = resolver
        scheduler = resolver.resolve(TrioAlertManager.self)!.modalScheduler
        let phone = phone
        state.khAppReturnDevice = Treatments.KHAppReturn.Device(
            open: { phone.opened.append($0) },
            isAppActive: { phone.isActive },
            isAnythingPresented: { phone.isCovered },
            makeContext: { stack.newTaskContext() }
        )
        state.maxCarbs = 250
        state.maxFat = 250
        state.maxProtein = 250
        state.maxBolus = 10
        state.applyPrefill(45)

        let reading = GlucoseStored(context: stack.persistentContainer.viewContext)
        reading.date = Date()
        state.glucoseFromPersistence = [reading]

        state.router.mainModalScreen.send(.treatmentView(prefillCarbs: 45))
        // Trio closes the sheet when the determination arrives.
        let router = state.router!
        aps.onDetermination = { router.mainModalScreen.send(nil) }
    }

    /// Presses the button and waits until the treatment has surely come to its end.
    private func press(seconds: Double = 2) async throws {
        state.invokeTreatmentsTask()
        try await Task.sleep(for: .seconds(seconds))
    }

    private var returned: Bool { phone.opened == [Treatments.KHAppReturn.url] }

    private func count(_ entity: String) async throws -> Int {
        let context = stack.newTaskContext()
        return try await context.perform { try context.count(for: NSFetchRequest<NSManagedObject>(entityName: entity)) }
    }

    @Test("Accepted bolus: back, once") func accepted() async throws {
        state.amount = 1.35
        try await press()
        #expect(aps.boluses == [1.35])
        #expect(returned)
    }

    @Test("A second treatment from the same sheet does not switch again") func switchesOnce() async throws {
        state.amount = 1
        try await press()
        #expect(returned)
        state.router.mainModalScreen.send(.treatmentView(prefillCarbs: 45))
        // Another time, so that its entries count as its own.
        state.date = Date().addingTimeInterval(60)
        try await press()
        #expect(aps.boluses.count == 2)
        #expect(try await count("CarbEntryStored") == 2)
        #expect(returned)
    }

    @Test("The time of the acceptance counts, not the end of the bolus call") func acceptanceTime() async throws {
        state.amount = 1
        aps.duringBolus = { try? await Task.sleep(for: .seconds(1.5)) }
        let pressed = Date()
        try await press(seconds: 3)
        let confirmedAt = try #require(state.currentPress?.confirmedAt)
        #expect(confirmedAt.timeIntervalSince(pressed) < 1.4)
        #expect(aps.acceptedAt.map { abs($0.timeIntervalSince(confirmedAt)) < 0.2 } == true)
    }

    @Test("Trio's own cancel notes the time, also without a running bolus") func realCancel() async throws {
        let real = try #require(state.resolver?.resolve(APSManager.self))
        #expect(real.bolusCancelRequestedAt.value == nil)
        await real.cancelBolus(nil)
        #expect(real.bolusCancelRequestedAt.value != nil)
    }

    @Test("A value that was not taken over is still shown: stays") func rejectedValueShown() async throws {
        state.amount = 1
        let state = state
        aps.duringBolus = { await MainActor.run { _ = state.applyPrefillUpdate(52) } }
        try await press()
        #expect(aps.boluses == [1])
        #expect(phone.opened.isEmpty)
    }

    @Test("Stale glucose does not overwrite the word about the saved carbs") func staleGlucoseKeepsError() async throws {
        state.unlockmanager = FakeUnlock(fails: true)
        state.glucoseFromPersistence = []
        state.amount = 1
        try await press()
        #expect(state.showDeterminationFailureAlert)
        #expect(state.determinationFailureMessage.contains("45 g"))
        // The sheet stays, else it would take the error away.
        #expect(state.router.mainModalScreen.value != nil)
    }

    @Test(
        "Stale glucose after saved external insulin closes the sheet, nothing invites to enter it again"
    )  func staleGlucoseExternalInsulin() async throws {
        state.glucoseFromPersistence = []
        state.externalInsulin = true
        state.amount = 1
        aps.determinationFails = true
        try await press()
        #expect(try await count("BolusStored") == 1)
        #expect(try await count("CarbEntryStored") == 1)
        #expect(state.showDeterminationFailureAlert)
        #expect(state.router.mainModalScreen.value == nil)
        #expect(phone.opened.isEmpty)
    }

    @Test("Stale glucose without an error of ours closes the sheet as before") func staleGlucoseCloses() async throws {
        state.glucoseFromPersistence = []
        state.amount = 1
        try await press()
        #expect(aps.boluses == [1])
        #expect(state.determinationFailureMessage == "Glucose data is stale")
        #expect(state.router.mainModalScreen.value == nil)
    }

    @Test("Refused bolus: stays") func refused() async throws {
        state.amount = 1
        aps.accepts = false
        try await press()
        #expect(aps.boluses == [1])
        #expect(phone.opened.isEmpty)
    }

    @Test("Accepted, then refused from the same sheet: stays") func acceptedThenRefused() async throws {
        state.amount = 1
        phone.isCovered = true // the first one stays because of this
        try await press(seconds: 4.5)
        #expect(phone.opened.isEmpty)
        phone.isCovered = false
        state.router.mainModalScreen.send(.treatmentView(prefillCarbs: 45))
        aps.accepts = false
        try await press()
        #expect(aps.boluses.count == 2)
        #expect(phone.opened.isEmpty)
    }

    @Test("Authentication cancelled: no bolus, stays, and says that the carbs are saved") func notUnlocked() async throws {
        state.unlockmanager = FakeUnlock(fails: true)
        state.amount = 1
        try await press()
        #expect(aps.boluses.isEmpty)
        #expect(phone.opened.isEmpty)
        #expect(try await count("CarbEntryStored") == 1)
        #expect(state.showDeterminationFailureAlert)
        #expect(state.determinationFailureMessage.contains("45 g"))
    }

    @Test(
        "Authentication cancelled: no word about carbs that are not ours or not stored",
        arguments: [true, false]
    ) func notUnlockedWithoutNote(ours: Bool) async throws {
        let other = try await CoreDataStack.createForTests()
        state.unlockmanager = FakeUnlock(fails: true)
        state.amount = 1
        if ours {
            state.khAppReturnDevice.makeContext = { other.newTaskContext() } // not found
        } else {
            state.prefilledCarbs = nil
        }
        try await press()
        #expect(state.showDeterminationFailureAlert)
        #expect(!state.determinationFailureMessage.contains("45"))
    }

    @Test(
        "Cancelled in the sheet or anywhere else: stays",
        arguments: [true, false]
    ) func cancelled(inSheet: Bool) async throws {
        state.amount = 1
        let (state, aps) = (state, aps)
        aps.duringBolus = {
            if inSheet { state.cancelBolus() } else { await aps.cancelBolus(nil) }
            try? await Task.sleep(for: .milliseconds(200))
        }
        try await press()
        #expect(phone.opened.isEmpty)
    }

    @Test("A cancel before the press says nothing about it") func cancelledEarlier() async throws {
        await aps.cancelBolus(nil)
        state.amount = 1
        try await press()
        #expect(returned)
    }

    @Test("Only alerts of the pump or a bolus keep Trio in front", arguments: [
        ("trio.aps", "bolusFailed", true), ("trio.aps", "deliveryUncertain", true),
        ("trio.aps", "loop.notActive.w1", false), ("Trio", "glucose.low.1", false), ("Trio", "glucose.urgentLow.1", false)
    ]) func alertActive(manager: String, identifier: String, stays: Bool) async throws {
        let content = LoopKit.Alert.Content(title: "T", body: "B", acknowledgeActionButtonLabel: "OK")
        scheduler.seedForTesting([LoopKit.Alert(
            identifier: LoopKit.Alert.Identifier(managerIdentifier: manager, alertIdentifier: identifier),
            foregroundContent: content, backgroundContent: content, trigger: .immediate,
            interruptionLevel: .timeSensitive, sound: nil
        )])
        state.amount = 1
        try await press()
        #expect(returned == !stays)
    }

    @Test("The pump's own alerts are known by its identifier") func pumpAlerts() {
        func concerns(_ manager: String) -> Bool {
            Treatments.KHAppReturn.concernsPump(
                LoopKit.Alert.Identifier(managerIdentifier: manager, alertIdentifier: "x"), pump: "Omni"
            )
        }
        #expect(concerns("Omni"))
        #expect(concerns("Omni:pumpFault"))
        #expect(!concerns("LibreLoop"))
        #expect(!concerns("Trio"))
    }

    @Test("The sheet never closes: stays") func sheetStuck() async throws {
        aps.onDetermination = {}
        state.amount = 1
        try await press(seconds: 4.5)
        #expect(phone.opened.isEmpty)
    }

    @Test("The sheet closed a while before the bolus call ends: back") func loopRunning() async throws {
        let router = state.router!
        aps.duringBolus = {
            router.mainModalScreen.send(nil)
            try? await Task.sleep(for: .seconds(2))
        }
        state.amount = 1
        try await press(seconds: 4)
        #expect(returned)
    }

    @Test("Something covers the screen, or Trio is not in front: stays", arguments: [
        true,
        false
    ]) func coveredOrInactive(covered: Bool) async throws {
        phone.isCovered = covered
        phone.isActive = covered
        state.amount = 1
        try await press(seconds: 4.5)
        #expect(phone.opened.isEmpty)
    }

    @Test("Trio becomes active a second later, after Face ID: back") func activeAfterFaceID() async throws {
        phone.isActive = false
        state.amount = 1
        state.invokeTreatmentsTask()
        try await Task.sleep(for: .seconds(1.2))
        #expect(phone.opened.isEmpty)
        phone.isActive = true
        try await Task.sleep(for: .seconds(1))
        #expect(returned)
    }

    @Test("Two presses at once: stays") func twoPresses() async throws {
        state.amount = 1
        state.invokeTreatmentsTask()
        try await press()
        #expect(phone.opened.isEmpty)
    }

    @Test("Without the prefill nothing switches") func withoutPrefill() async throws {
        state.prefilledCarbs = nil
        state.amount = 1
        try await press()
        #expect(aps.boluses == [1])
        #expect(phone.opened.isEmpty)
    }

    @Test("Carbs not stored: stays although the bolus was accepted") func carbsNotStored() async throws {
        let other = try await CoreDataStack.createForTests()
        state.khAppReturnDevice.makeContext = { other.newTaskContext() }
        state.amount = 1
        try await press()
        #expect(aps.boluses == [1])
        #expect(phone.opened.isEmpty)
    }

    @Test("Carbs alone: back, no bolus") func carbsOnly() async throws {
        try await press()
        #expect(aps.boluses.isEmpty)
        #expect(try await count("CarbEntryStored") == 1)
        #expect(returned)
    }

    @Test("Fat or protein alone: stays") func fatOnly() async throws {
        state.carbs = 0
        state.fat = 30
        try await press()
        #expect(phone.opened.isEmpty)
    }

    @Test(
        "Fat with the carbs: back only with stored carb equivalents",
        arguments: [(Decimal(40), true), (Decimal(1), false)]
    ) func fatWithCarbs(fat: Decimal, switches: Bool) async throws {
        state.fat = fat
        try await press()
        #expect(returned == switches)
    }

    @Test("External insulin with decimals is found in the store", arguments: [
        "0.05",
        "1.35",
        "2.7",
        "10"
    ]) func external(amount: String) async throws {
        state.externalInsulin = true
        state.amount = try #require(Decimal(string: amount))
        try await press()
        #expect(aps.boluses.isEmpty)
        #expect(try await count("BolusStored") == 1)
        #expect(returned)
    }

    @Test("External insulin that is not found: stays") func externalNotFound() async throws {
        state.externalInsulin = true
        state.amount = 1
        // Trio stores a future time as now.
        state.date = Date().addingTimeInterval(600)
        try await press()
        #expect(try await count("BolusStored") == 1)
        #expect(phone.opened.isEmpty)
    }
}

@MainActor private final class FakePhone {
    var opened: [URL] = []
    var isActive = true
    var isCovered = false
}

private struct FakeUnlock: UnlockManager {
    var fails = false
    func unlock() async throws -> Bool {
        if fails { throw CancellationError() }
        return true
    }
}

/// A pump that accepts or refuses; nothing of it leaves the test.
private final class FakeAPSManager: APSManager, @unchecked Sendable {
    var accepts = true
    var boluses: [Double] = []
    var acceptedAt: Date?
    var duringBolus: () async -> Void = {}
    var onDetermination: () -> Void = {}
    var determinationFails = false

    func enactBolus(amount: Double, isSMB _: Bool, callback: ((Bool, String) -> Void)?) async {
        boluses.append(amount)
        if accepts { acceptedAt = Date() }
        callback?(accepts, "")
        await duringBolus()
        onDetermination()
    }

    func determineBasalSync() async throws {
        onDetermination()
        if determinationFails { throw APSError.apsError(message: "Glucose data is stale") }
    }

    func cancelBolus(_: ((Bool, String) -> Void)?) async { bolusCancelRequestedAt.send(Date()) }

    let bolusCancelRequestedAt = CurrentValueSubject<Date?, Never>(nil)
    var pumpManager: PumpManagerUI?
    var bluetoothManager: BluetoothStateManager? { nil }
    let pumpDisplayState = CurrentValueSubject<PumpDisplayState?, Never>(nil)
    let pumpName = CurrentValueSubject<String, Never>("")
    let isLooping = CurrentValueSubject<Bool, Never>(false)
    var lastLoopDate: Date { .distantPast }
    let lastLoopDateSubject = PassthroughSubject<Date, Never>()
    let bolusProgress = CurrentValueSubject<Decimal?, Never>(nil)
    let pumpExpiresAtDate = CurrentValueSubject<Date?, Never>(nil)
    let pumpActivatedAtDate = CurrentValueSubject<Date?, Never>(nil)
    var isManualTempBasal: Bool { false }
    var isScheduledBasal: Bool? { nil }
    var isSuspended: Bool { false }
    let lastError = CurrentValueSubject<Error?, Never>(nil)
    let iobFileDidUpdate = PassthroughSubject<Void, Never>()
    func heartbeat(date _: Date) {}
    func markNextLoopUserInitiated() {}
    func determineBasal() async throws {}
    func roundBolus(amount: Decimal) -> Decimal { amount }
    func simulateDetermineBasal(
        simulatedCarbsAmount _: Decimal, simulatedBolusAmount _: Decimal, simulatedCarbsDate _: Date?
    ) async -> Determination? { nil }
}
