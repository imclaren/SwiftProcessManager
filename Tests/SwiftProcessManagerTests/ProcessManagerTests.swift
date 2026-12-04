import XCTest
@testable import SwiftProcessManager

final class ProcessManagerTests: XCTestCase {

    final class Box<T>: @unchecked Sendable {
        let lock = NSLock()
        var value: T
        init(_ value: T) { self.value = value }
        func update(_ f: (inout T) -> Void) { lock.lock(); f(&value); lock.unlock() }
        func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// The output arrives without empty strings, and the exit status is reported.
    func testOutputAndExitStatus() async throws {
        let pm = ProcessManager()
        pm.addArgument("-c")
        pm.addArgument("echo hello; exit 3")
        let output = Box([String]())
        let status = expectation(description: "termination")
        let result = Box<(Int32, Process.TerminationReason)?>(nil)
        await pm.RunProces(
            binURL: URL(fileURLWithPath: "/bin/sh"),
            standardOutput: { s in output.update { $0.append(s) } },
            taskTermination: { code, reason in
                result.update { $0 = (code, reason) }
                status.fulfill()
            }
        )
        await fulfillment(of: [status], timeout: 5)

        // Give the output handler time to see the end of the output.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(output.get().joined(), "hello\n")
        XCTAssertFalse(output.get().contains(""))
        XCTAssertEqual(result.get()?.0, 3)
        XCTAssertEqual(result.get()?.1, .exit)
    }

    /// A binary that cannot start is retried with a pause.
    func testRetryPauses() async throws {
        let pm = ProcessManager()
        let attempts = Box(0)
        let task = Task {
            await pm.RunProces(
                binURL: URL(fileURLWithPath: "/nonexistent/binary"),
                withRetry: true,
                retryDelay: 0.2,
                taskExitNotification: { error in
                    XCTAssertNotNil(error)
                    attempts.update { $0 += 1 }
                }
            )
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        pm.cancel()
        await task.value
        XCTAssertGreaterThanOrEqual(attempts.get(), 2)
        XCTAssertLessThanOrEqual(attempts.get(), 7)
    }
}
