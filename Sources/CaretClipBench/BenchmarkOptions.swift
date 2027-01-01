enum BenchmarkError: Error {
    case usage
    case invalidSample(String)
    case footprint(Int32)
}

enum Scale: String, CaseIterable, Encodable {
    case one = "1k"
    case ten = "10k"
    case fifty = "50k"

    var searchBudget: Double {
        switch self {
        case .one: 1
        case .ten: 4
        case .fifty: 10
        }
    }

    var count: Int {
        switch self {
        case .one: 1000
        case .ten: 10000
        case .fifty: 50000
        }
    }
}

struct BenchmarkOptions {
    enum Format: String { case markdown, json }

    var scales = Scale.allCases
    var format = Format.markdown
    var checkBudget = false

    init(_ arguments: [String]) throws {
        var iterator = arguments.makeIterator()
        var flags: Set<String> = []
        while let flag = iterator.next() {
            guard flags.insert(flag).inserted else { throw BenchmarkError.usage }
            switch flag {
            case "--scale":
                guard let value = iterator.next() else { throw BenchmarkError.usage }
                scales = try value.split(separator: ",", omittingEmptySubsequences: false).map {
                    guard let scale = Scale(rawValue: String($0)) else { throw BenchmarkError.usage }
                    return scale
                }
                guard !scales.isEmpty, Set(scales).count == scales.count else { throw BenchmarkError.usage }
            case "--format":
                guard let value = iterator.next(), let parsed = Format(rawValue: value) else { throw BenchmarkError.usage }
                format = parsed
            case "--check-budget": checkBudget = true
            default: throw BenchmarkError.usage
            }
        }
    }
}
