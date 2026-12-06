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

    /// Run /bin/sh with a script and the given standard input, and return its output and exit status.
    func runShell(_ script: String, standardInput: Data?) async throws -> (String, Int32?) {
        let pm = ProcessManager()
        pm.addArgument("-c")
        pm.addArgument(script)
        let output = Box([String]())
        let status = expectation(description: "termination")
        let result = Box<Int32?>(nil)
        await pm.RunProces(
            binURL: URL(fileURLWithPath: "/bin/sh"),
            standardInput: standardInput,
            standardOutput: { s in output.update { $0.append(s) } },
            taskTermination: { code, _ in
                result.update { $0 = code }
                status.fulfill()
            }
        )
        await fulfillment(of: [status], timeout: 10)

        // Give the output handler time to see the end of the output.
        try await Task.sleep(nanoseconds: 300_000_000)
        return (output.get().joined(), result.get())
    }

    /// The data is written to the binary's standard input, which is then closed, so that a binary that reads to the end of the file exits.
    func testStandardInput() async throws {
        let (output, status) = try await runShell("cat", standardInput: Data("{\"key\":\"abc\"}\n".utf8))
        XCTAssertEqual(output, "{\"key\":\"abc\"}\n")
        XCTAssertEqual(status, 0)
    }

    /// Empty data gives the binary an empty standard input, not the app's.
    func testEmptyStandardInput() async throws {
        let (output, status) = try await runShell("wc -c | tr -d ' '", standardInput: Data())
        XCTAssertEqual(output, "0\n")
        XCTAssertEqual(status, 0)
    }

    /// Data larger than the buffer of a pipe is written whole.
    func testLargeStandardInput() async throws {
        let data = Data(repeating: 0x61, count: 1 << 20)
        let (output, status) = try await runShell("wc -c | tr -d ' '", standardInput: data)
        XCTAssertEqual(output, "\(1 << 20)\n")
        XCTAssertEqual(status, 0)
    }

    /// A binary that exits without reading its standard input does not stop the app with SIGPIPE.
    func testStandardInputNotRead() async throws {
        let data = Data(repeating: 0x61, count: 1 << 20)
        let (output, status) = try await runShell("exec 0<&-; echo done", standardInput: data)
        XCTAssertEqual(output, "done\n")
        XCTAssertEqual(status, 0)
    }

    /// The data is written again each time the binary is restarted.
    func testStandardInputOnEachRestart() async throws {
        let pm = ProcessManager()
        pm.addArgument("-c")
        pm.addArgument("cat")
        let output = Box([String]())
        let runs = Box(0)
        let task = Task {
            await pm.RunProces(
                binURL: URL(fileURLWithPath: "/bin/sh"),
                withRetry: true,
                retryDelay: 0.1,
                standardInput: Data("x".utf8),
                standardOutput: { s in output.update { $0.append(s) } },
                taskTermination: { _, _ in
                    runs.update { $0 += 1 }
                    if runs.get() >= 3 {
                        pm.cancel()
                    }
                }
            )
        }
        await task.value
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertGreaterThanOrEqual(runs.get(), 3)
        XCTAssertEqual(output.get().joined(), String(repeating: "x", count: runs.get()))
    }
}
