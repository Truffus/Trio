import CoreData
import Foundation
import LoopKit
import UIKit

enum Treatments {
    enum Config {}
}

extension Treatments {
    /// Parses `<scheme>://carbs?value=<g>` deep links from the KH app.
    /// Anything outside `range` or not matching the strict shape is ignored (nil),
    /// so no sheet is opened for a malformed or out-of-range request.
    enum CarbPrefill {
        /// A prefill URL that came while Trio could not show the sheet: it was still
        /// starting, or another sheet or alert was open. Used once, or forgotten.
        struct Waiting {
            /// Older than this, the person is doing something else by now.
            static let maxAge: TimeInterval = 60

            private var kept: (url: URL, at: Date)?

            /// Keeps the newest prefill URL; any other URL changes nothing.
            mutating func keep(_ url: URL, at date: Date) {
                guard URLComponents(url: url, resolvingAgainstBaseURL: false)?.host == "carbs" else { return }
                kept = (url, date)
            }

            /// The kept URL, only while it is fresh.
            func next(now: Date) -> URL? {
                guard let kept, (0 ... Self.maxAge).contains(now.timeIntervalSince(kept.at)) else { return nil }
                return kept.url
            }

            /// Hands the URL out once, and only while it is fresh.
            mutating func take(now: Date) -> URL? {
                defer { kept = nil }
                return next(now: now)
            }

            /// What an arriving URL means for the kept one: it waits itself, or it is
            /// used now and an older one must not replace it later.
            mutating func arrived(_ url: URL, action: Action, at date: Date) {
                switch action {
                case .wait: keep(url, at: date)
                case .open,
                     .updateOpenSheet: forget()
                case .ignore: break
                }
            }

            mutating func forget() { kept = nil }

            /// What to do now with the kept URL.
            enum Step: Equatable {
                case use
                case wait
                /// Nothing is kept, or it is too old.
                case end
            }

            /// `action` is what the URL would do on the current screen. Behind another
            /// app it only waits: a sheet opened there would surprise the person later.
            func step(now: Date, appIsActive: Bool, action: (URL) -> Action) -> Step {
                guard let url = next(now: now) else { return .end }
                guard appIsActive, action(url) != .wait else { return .wait }
                return .use
            }

            /// Forgets a URL that became too old and returns it, for the log.
            mutating func dropExpired(now: Date) -> URL? {
                guard let kept, next(now: now) == nil else { return nil }
                forget()
                return kept.url
            }
        }

        /// Carbs that Trio saved already, with the grams the KH app proposes now.
        struct SavedEarlier: Equatable {
            /// The time of a meal can be moved, and a sheet can stay open for long.
            static let maxDistance: TimeInterval = 90 * 60

            let grams: Decimal
            /// The time of the meal.
            let date: Date

            /// Reads the entry nearest to `now`, up to 90 minutes before or after it;
            /// nil when there is none or the store is not readable.
            static func find(
                _ grams: Decimal, now: Date, in context: NSManagedObjectContext
            ) async -> SavedEarlier? {
                await context.perform {
                    let request = CarbEntryStored.fetchRequest()
                    request.predicate = NSPredicate(
                        format: "isFPU == NO AND carbs == %lf AND date >= %@ AND date <= %@",
                        Double(truncating: grams as NSDecimalNumber),
                        now.addingTimeInterval(-maxDistance) as NSDate, now.addingTimeInterval(maxDistance) as NSDate
                    )
                    let dates = ((try? context.fetch(request)) ?? []).compactMap(\.date)
                    return dates
                        .min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
                        .map { SavedEarlier(grams: grams, date: $0) }
                }
            }
        }

        /// A value from the KH app that the open sheet did not take over.
        struct Rejection: Equatable {
            let grams: Decimal
            /// The button was pressed: the last meal may be stored already.
            let isSent: Bool
        }

        /// Accepted gram range for a prefill.
        static let range: ClosedRange<Decimal> = 1 ... 250

        /// What `TrioApp.handleURL` should do with a `carbs?value=` deep link, given
        /// the modals currently on screen.
        enum Action: Equatable {
            /// Leave everything alone: the URL is malformed or out of range.
            case ignore
            /// The screen is occupied by another sheet or alert: try again when it is free.
            case wait
            /// No sheet is open: open the treatments sheet with these grams prefilled.
            case open(Decimal)
            /// The treatments sheet is already open: offer these grams to it. The
            /// sheet itself decides whether they may replace an untouched prefill.
            case updateOpenSheet(Decimal)
        }

        /// 1-3 integer digits with an optional 1-2 digit fraction part. `\A`/`\z`
        /// rather than `^`/`$`, because in ICU `$` also matches before a trailing
        /// newline. Checked before `Decimal(string:)` because that parser accepts
        /// prefixes: "42abc" would otherwise parse as 42.
        private static let valueRegex = try? NSRegularExpression(
            pattern: "\\A[0-9]{1,3}(\\.[0-9]{1,2})?\\z"
        )

        /// Returns the requested grams, rounded to whole grams (the carb field shows
        /// no decimals), or nil if `url` is not exactly one well-formed `value` query
        /// item on the `carbs` host.
        static func grams(from url: URL) -> Decimal? {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.host == "carbs",
                  components.path.isEmpty || components.path == "/",
                  let queryItems = components.queryItems,
                  queryItems.count == 1,
                  queryItems.first?.name == "value",
                  let rawValue = queryItems.first?.value,
                  isStrictDecimal(rawValue),
                  let value = Decimal(string: rawValue, locale: Locale(identifier: "en_US_POSIX")),
                  range.contains(value)
            else { return nil }

            return rounded(value, scale: 0, roundingMode: .plain)
        }

        /// Decides what to do with a `carbs?value=` deep link. `modal` and
        /// `secondaryModal` are the router's current modal values; any non-nil
        /// secondary modal means the screen is occupied and the URL has to wait.
        /// `otherSheetPresented` is true when a view controller is presented over
        /// the app's root that the router does not know about (e.g. a local sheet
        /// inside a feature view); SwiftUI cannot present a second sheet over it,
        /// so the URL waits when the router shows no modal of its own.
        static func action(
            for url: URL,
            modal: Screen?,
            secondaryModal: Any?,
            otherSheetPresented: Bool
        ) -> Action {
            guard let grams = grams(from: url) else { return .ignore }
            guard secondaryModal == nil else { return .wait }
            switch modal {
            case nil: return otherSheetPresented ? .wait : .open(grams)
            case .treatmentView: return .updateOpenSheet(grams)
            case .some: return .wait
            }
        }

        private static func isStrictDecimal(_ rawValue: String) -> Bool {
            guard let valueRegex else { return false }
            return valueRegex.firstMatch(
                in: rawValue,
                options: [],
                range: NSRange(location: 0, length: rawValue.utf16.count)
            ) != nil
        }
    }
}

extension Treatments {
    /// Decides whether Trio goes back to the KH app after a treatment that started
    /// from its `carbs?value=` URL. Pure, and it fails closed: whatever is unknown
    /// keeps Trio in front. It only ever opens `url`, which carries no data.
    enum KHAppReturn {
        static let url = URL(string: "khcalc://trio-fertig")!

        /// A later switch would surprise the person: they may be doing something else.
        static let maxDelay: TimeInterval = 10

        /// One press of the treatment button: what was entered, and what is known
        /// about it since. The press is handed through the whole treatment, so a
        /// report of one press never confirms another.
        @MainActor final class Press {
            let startedAt = Date()
            let carbs: Decimal
            let date: Date
            let isInsulinGiven: Bool
            /// External insulin of this press; nil for a pump bolus or none.
            let externalInsulin: Decimal?
            let hasFatOrProtein: Bool

            var storedBefore: StoredEntries?
            /// Links the carb equivalents of fat and protein to their entry.
            var fpuID: UUID?
            /// When the pump accepted the bolus, or when external insulin or carbs
            /// without insulin were saved; nil while refused, failed or unknown.
            var confirmedAt: Date?

            init(carbs: Decimal, date: Date, isInsulinGiven: Bool, externalInsulin: Decimal?, hasFatOrProtein: Bool) {
                self.carbs = carbs
                self.date = date
                self.isInsulinGiven = isInsulinGiven
                self.externalInsulin = externalInsulin
                self.hasFatOrProtein = hasFatOrProtein
            }
        }

        /// How many entries with the values of a press the store holds. Saving reports
        /// no failure, so they are counted before and after it.
        struct StoredEntries: Equatable {
            var carbs: Int
            var externalInsulin: Int
            var carbEquivalents: Int

            /// Exactly one new entry of each entered kind. Two presses at once, and fat
            /// or protein too small for carb equivalents, count as not stored.
            func holdsPress(since before: StoredEntries, externalInsulin hasExternal: Bool, fatOrProtein: Bool) -> Bool {
                carbs == before.carbs + 1
                    && (!hasExternal || externalInsulin == before.externalInsulin + 1)
                    && (!fatOrProtein || carbEquivalents > 0)
            }

            /// Reads with a context that sees the store only; nil when not readable.
            static func count(
                carbs: Decimal, date: Date, externalInsulin: Decimal?, fpuID: UUID?,
                in context: NSManagedObjectContext
            ) async -> StoredEntries? {
                await context.perform {
                    let carbRequest = CarbEntryStored.fetchRequest()
                    carbRequest.predicate = NSPredicate(
                        format: "isFPU == NO AND date == %@ AND carbs == %lf",
                        date as NSDate, Double(truncating: carbs as NSDecimalNumber)
                    )
                    var counts = StoredEntries(carbs: 0, externalInsulin: 0, carbEquivalents: 0)
                    do {
                        counts.carbs = try context.count(for: carbRequest)
                        if let externalInsulin {
                            let request = PumpEventStored.fetchRequest()
                            request.predicate = NSPredicate(
                                format: "timestamp == %@ AND bolus.isExternal == YES AND bolus.amount == %@",
                                date as NSDate, externalInsulin as NSDecimalNumber
                            )
                            counts.externalInsulin = try context.count(for: request)
                        }
                        if let fpuID {
                            let request = CarbEntryStored.fetchRequest()
                            request.predicate = NSPredicate(format: "isFPU == YES AND fpuID == %@", fpuID as CVarArg)
                            counts.carbEquivalents = try context.count(for: request)
                        }
                        return counts
                    } catch {
                        return nil
                    }
                }
            }
        }

        /// The parts of the phone the way back touches; tests put their own in.
        struct Device {
            var open: @MainActor(URL) -> Void
            var isAppActive: @MainActor() -> Bool
            /// A sheet or an alert of any window, also one the router does not know.
            var isAnythingPresented: @MainActor() -> Bool
            var makeContext: () -> NSManagedObjectContext

            static let live = Device(
                open: { UIApplication.shared.open($0) },
                isAppActive: { UIApplication.shared.applicationState == .active },
                isAnythingPresented: {
                    UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }
                        .flatMap(\.windows)
                        .contains { $0.rootViewController?.presentedViewController != nil }
                },
                makeContext: { CoreDataStack.shared.newTaskContext() }
            )
        }

        /// Alerts of the pump or a bolus keep Trio in front. Glucose, sensor and loop
        /// alerts do not: the person hears of them anyway (decision of 17.12.2026).
        static func concernsPump(_ alert: LoopKit.Alert.Identifier, pump: String?) -> Bool {
            if alert.managerIdentifier == "trio.aps" {
                let others: [TrioAlertCategory] = [
                    .notLooping, .algorithmError, .glucoseDataStale, .sensorFailure, .commsTransient
                ]
                return !alert.alertIdentifier.hasPrefix("loop.notActive")
                    && !others.contains { $0.alertIdentifier == alert.alertIdentifier }
            }
            guard let pump else { return false }
            // A pod fault comes from "Omni:pumpFault".
            return alert.managerIdentifier == pump || alert.managerIdentifier.hasPrefix(pump + ":")
        }

        struct Facts {
            /// This sheet has switched before.
            var hasReturned: Bool
            /// Everything entered was read back from the store.
            var entriesStored: Bool
            var confirmedAt: Date?
            /// Somebody asked to cancel a bolus since the press, anywhere in Trio.
            var cancelRequested: Bool
            /// The sheet shows an error or a value it did not take over, or Trio an
            /// alert of the pump (`concernsPump`).
            var alertShown: Bool
            /// No sheet is open, not even one that is just closing.
            var screenIsFree: Bool
            var appIsActive: Bool
        }

        static func shouldOpen(_ facts: Facts, now: Date) -> Bool {
            guard !facts.hasReturned, facts.entriesStored, !facts.cancelRequested, !facts.alertShown,
                  facts.screenIsFree, facts.appIsActive,
                  let confirmedAt = facts.confirmedAt
            else { return false }
            return (0 ... maxDelay).contains(now.timeIntervalSince(confirmedAt))
        }
    }
}

protocol TreatmentsProvider: Provider {
    func getPumpSettings() async -> PumpSettings
    func getBasalProfile() async -> [BasalProfileEntry]
    func getCarbRatios() async -> CarbRatios
    func getBGTargets() async -> BGTargets
    func getISFValues() async -> InsulinSensitivities
}
