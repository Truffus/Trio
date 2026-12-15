import Foundation

enum Treatments {
    enum Config {}
}

extension Treatments {
    /// Parses `<scheme>://carbs?value=<g>` deep links from the KH app.
    /// Anything outside `range` or not matching the strict shape is ignored (nil),
    /// so no sheet is opened for a malformed or out-of-range request.
    enum CarbPrefill {
        /// Accepted gram range for a prefill.
        static let range: ClosedRange<Decimal> = 1...250

        /// What `TrioApp.handleURL` should do with a `carbs?value=` deep link, given
        /// the modals currently on screen.
        enum Action: Equatable {
            /// Leave everything alone: the URL is malformed or out of range, or the
            /// screen is occupied by another modal.
            case ignore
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
        /// secondary modal means the screen is occupied and the URL is ignored.
        /// `otherSheetPresented` is true when a view controller is presented over
        /// the app's root that the router does not know about (e.g. a local sheet
        /// inside a feature view); SwiftUI cannot present a second sheet over it,
        /// so the URL is ignored when the router shows no modal of its own.
        static func action(
            for url: URL,
            modal: Screen?,
            secondaryModal: Any?,
            otherSheetPresented: Bool
        ) -> Action {
            guard let grams = grams(from: url) else { return .ignore }
            guard secondaryModal == nil else { return .ignore }
            switch modal {
            case nil: return otherSheetPresented ? .ignore : .open(grams)
            case .treatmentView: return .updateOpenSheet(grams)
            case .some: return .ignore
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

protocol TreatmentsProvider: Provider {
    func getPumpSettings() async -> PumpSettings
    func getBasalProfile() async -> [BasalProfileEntry]
    func getCarbRatios() async -> CarbRatios
    func getBGTargets() async -> BGTargets
    func getISFValues() async -> InsulinSensitivities
}
