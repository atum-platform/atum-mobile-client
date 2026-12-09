/// Swift's task groups have no limit of their own. This runs `transform` over
/// `inputs` with at most `limit` in flight, and returns the results in input
/// order whatever order they finish in (M-C4).
public enum BoundedConcurrency {
    public static func map<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], limit: Int,
        _ transform: @escaping @Sendable (Input) async -> Output
    ) async -> [Output] {
        guard inputs.count > 1, limit > 1 else {
            var outputs = [Output]()
            outputs.reserveCapacity(inputs.count)
            for input in inputs { outputs.append(await transform(input)) }
            return outputs
        }
        return await withTaskGroup(of: (Int, Output).self) { group in
            var outputs = [Output?](repeating: nil, count: inputs.count)
            var next = 0
            while next < min(limit, inputs.count) {
                let index = next
                let input = inputs[index]
                next += 1
                group.addTask { (index, await transform(input)) }
            }
            while let (index, output) = await group.next() {
                outputs[index] = output
                guard next < inputs.count else { continue }
                let following = next
                let input = inputs[following]
                next += 1
                group.addTask { (following, await transform(input)) }
            }
            return outputs.map { $0! }
        }
    }
}
