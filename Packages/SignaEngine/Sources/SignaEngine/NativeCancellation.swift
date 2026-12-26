/// Bridge synchronous, per-operation checkpoints to throwing Swift code. Native
/// code must not retain either pointer or poll from another thread. It unwinds
/// its own handles before the original error crosses back into Swift.
struct NativeCancellation {
    typealias Callback = @convention(c) (UnsafeMutableRawPointer?) -> Int32

    let check: () throws -> Void
    var error: Error?

    static func run(
        _ check: (() throws -> Void)?,
        operation: (Callback?, UnsafeMutableRawPointer?) -> Int32
    ) throws -> Int32 {
        guard let check else { return operation(nil, nil) }
        var state = NativeCancellation(check: check)
        let result = withUnsafeMutablePointer(to: &state) { operation(pollNativeCancellation, $0) }
        if let error = state.error { throw error }
        return result
    }
}

private func pollNativeCancellation(_ context: UnsafeMutableRawPointer?) -> Int32 {
    guard let state = context?.assumingMemoryBound(to: NativeCancellation.self) else { return 0 }
    if state.pointee.error != nil { return 1 }
    do {
        try state.pointee.check()
        return 0
    } catch {
        state.pointee.error = error
        return 1
    }
}
