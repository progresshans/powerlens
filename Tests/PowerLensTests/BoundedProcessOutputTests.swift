import Foundation
import Testing
@testable import PowerLens

struct BoundedProcessOutputTests {
    /// A busy CI machine can need several seconds just to start a process, so
    /// these limits are far longer than the work itself. The stalled child still
    /// outlasts them, so a read that ends in time proves the child was stopped.
    private static let generousLimit: Duration = .seconds(60)
    private static let stalledChildSeconds = "180"

    @Test
    func successfulOutputIsReturned() async {
        #expect(await BoundedProcessOutput.read(executable: URL(fileURLWithPath: "/usr/bin/printf"),
                                                arguments: ["powermode 2\n"], timeout: 60) == "powermode 2\n")
    }

    @Test
    func timeoutTerminatesAStalledRead() async {
        let start = ContinuousClock.now
        let output = await BoundedProcessOutput.read(executable: URL(fileURLWithPath: "/bin/sleep"),
                                                    arguments: [Self.stalledChildSeconds], timeout: 0.05)
        #expect(output == nil)
        #expect(start.duration(to: .now) < Self.generousLimit)
    }

    @Test
    func cancellationReachesTheProcessBoundary() async throws {
        let start = ContinuousClock.now
        // The timeout is past the limit too, so it cannot stand in for the cancellation.
        let task = Task {
            await BoundedProcessOutput.read(executable: URL(fileURLWithPath: "/bin/sleep"),
                                            arguments: [Self.stalledChildSeconds], timeout: 120)
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        #expect(await task.value == nil)
        #expect(start.duration(to: .now) < Self.generousLimit)
    }
}
