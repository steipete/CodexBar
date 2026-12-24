import Foundation

extension CostUsageScanner {
    /// How long the price of a request holds. Copied sessions can make the owner of a day's requests ambiguous,
    /// and that only shows once all sessions of a report are combined.
    enum CodexRequestBasis {
        /// The vendor's own amount, or no amount at all. Other sessions cannot change either.
        case settled
        /// A list price. It needs a day and model whose requests clearly belong together.
        case estimated
        /// Free with the plan, as long as the report can price the model at all.
        case included
    }

    /// One request of the exact timeline. Only quota windows and the request list of a session need it.
    struct CodexReportRequest {
        let timestampUnixMs: Int64?
        let input: Int
        let output: Int
        let cost: Double?
        let basis: CodexRequestBasis
        let isComplete: Bool

        func amount(ownerIsClear: Bool, includesPlan: Bool) -> (costUSD: Double?, isComplete: Bool) {
            switch self.basis {
            case .settled: (self.cost, self.isComplete)
            case .estimated: (ownerIsClear ? self.cost : nil, self.isComplete)
            case .included: (ownerIsClear && includesPlan ? self.cost : nil, includesPlan)
            }
        }
    }

    enum CodexReportDetail {
        case sums
        case timeline
        /// Also keeps the wide rows, for the request list of one session.
        case rows
    }

    /// One session's requests to one model on one day, added up. Daily, project and session reports combine these
    /// sums, so a report never needs the rows of more than one session at a time.
    struct CodexReportGroup {
        struct TokenSums: Equatable {
            var input = 0
            var cached = 0
            var output = 0

            func adding(_ other: Self) -> Self? {
                let input = self.input.addingReportingOverflow(other.input)
                let cached = self.cached.addingReportingOverflow(other.cached)
                let output = self.output.addingReportingOverflow(other.output)
                guard !input.overflow, !cached.overflow, !output.overflow else { return nil }
                return Self(input: input.partialValue, cached: cached.partialValue, output: output.partialValue)
            }
        }

        private struct Hour {
            let start: Date
            /// Tokens of every request, and the amounts that hold in any report.
            var settled = HourlyBucket()
            var estimated = HourlyBucket()
            var hasEstimates = false
            var hasIncluded = false
        }

        private(set) var costs = CodexRowCostBreakdown()
        private(set) var savings = CostUsageCacheSavings()
        private(set) var reasoning = CostUsageDailyReport.OptionalCountAccumulator(0)
        /// `nil` once a request came without a vendor amount.
        private(set) var vendorPricedTokens: TokenSums? = TokenSums()
        /// One list per session. They stay separate so that combining sessions does not copy them.
        private(set) var requests: [[CodexReportRequest]] = []
        private(set) var rows: [CodexUsageRow] = []
        /// Requests arrive in order, so an hour can appear twice only after a clock change or in combined sessions.
        private var hours: [Hour] = []

        mutating func add(_ request: CodexReportRequest, hour: Date) {
            if self.hours.last?.start != hour { self.hours.append(Hour(start: hour)) }
            let index = self.hours.count - 1
            self.hours[index].settled.addTokens(request.input)
            self.hours[index].settled.addTokens(request.output)
            switch request.basis {
            case .settled:
                self.hours[index].settled.addCost(request.cost, isComplete: request.isComplete)
            case .estimated:
                self.hours[index].estimated.addCost(request.cost, isComplete: request.isComplete)
                self.hours[index].hasEstimates = true
            case .included:
                self.hours[index].hasIncluded = true
            }
        }

        mutating func add(_ row: CodexUsageRow, cost: Double?, savings: CostUsageCacheSavings, isPriority: Bool) {
            self.costs.add(row, cost: cost, isPriority: isPriority)
            self.savings.merge(savings)
            self.reasoning.add(row.reasoning)
            self.vendorPricedTokens = row.knownCostNanos != nil && (row.unpricedTokens ?? 0) == 0
                ? self.vendorPricedTokens?.adding(.init(input: row.input, cached: row.cached, output: row.output))
                : nil
        }

        mutating func keep(_ requests: [CodexReportRequest], rows: [CodexUsageRow]) {
            if !requests.isEmpty { self.requests.append(requests) }
            self.rows += rows
        }

        mutating func merge(_ other: Self) {
            self.costs.merge(other.costs)
            self.savings.merge(other.savings)
            self.reasoning.merge(other.reasoning)
            self.vendorPricedTokens = other.vendorPricedTokens.flatMap { self.vendorPricedTokens?.adding($0) }
            self.hours += other.hours
            self.requests += other.requests
            self.rows += other.rows
        }

        func addHours(ownerIsClear: Bool, includesPlan: Bool, to buckets: inout [Date: HourlyBucket]) {
            for hour in self.hours {
                buckets[hour.start, default: HourlyBucket()].merge(hour.settled)
                if hour.hasEstimates {
                    if ownerIsClear {
                        buckets[hour.start]?.merge(hour.estimated)
                    } else {
                        buckets[hour.start]?.addCost(nil)
                    }
                }
                if hour.hasIncluded {
                    buckets[hour.start]?.addCost(ownerIsClear && includesPlan ? 0 : nil)
                }
            }
        }
    }
}
