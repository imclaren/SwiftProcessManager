//
//  ProcessProvider.swift
//  SwiftProcessManager
//
//  Created by Iain McLaren on 12/7/2023.
//

import SwiftUI

#if os(macOS)

/// A ProcessManager error.
public enum ProcessManagerError: Error {
    /// Executable not found
    case executableNotFound
}

/// Run and monitor bundled binaries.
@available(iOS 13, macOS 10.15, *)
public class ProcessManager: ObservableObject {
    
    /// The Process variable used to run the procided binary.
    @Published public var task: Process
    
    /// Run and monitor bundled binaries.
    public init() {
        self.task = Process()
    }
    
    /// The arguments that are passed to the binary.
    public var arguments: [String] = [String]()
    
    /// Variable indicating whether ProcessManager has been cancelled.
    private var isCancelled: Bool = false
    
    /// Cancel the ProcessManager.  This also stops any running binary.
    public func cancel() {
        self.isCancelled = true
        self.terminateCurrentTask()
    }
    
    /// Terminate the currently running binary.
    /// If withRetry is set to true, the binary will restart.
    public func terminateCurrentTask() {
        DispatchQueue.main.async {
            if self.task.isRunning {
                self.task.terminate()
            }
        }
    }
    
    /// Add an argument to send to the binary.
    /// - Parameter value: Argument of type Any to add to the binary.
    public func addArgument<T>(_ value: T ) where T : Any {
        self.arguments.append("\(value)")
    }
    
    /// Add an argument to the binary in the form "-key=value".
    /// - Parameters:
    ///   - key: The key.
    ///   - value: The value.
    public func addArgument<T>(_ key: String, value: T ) where T : Any {
        self.arguments.append("-\(key)=\(value)")
    }
    
    /// Add the pid of this executable as an argument to the binary in the form "-key=PID".
    /// The binary can then use this PID to terminate when the calling parent terminates.
    /// - Parameter key: The argument..
    public func addPIDAsArgument(_ key: String) {
        self.addArgument(key, value: ProcessInfo.processInfo.processIdentifier)
    }
    
    /// The pause, in seconds, before a binary is restarted when RunProces is called with withRetry.
    public static let defaultRetryDelay: TimeInterval = 1

    /// Run the bundled binary.
    /// - Parameters:
    ///   - binName: The name of the bundled binary to run.
    ///   - withRetry: Restart the binary if it exits or cannot start.
    ///   - retryDelay: The pause, in seconds, before each restart.
    ///   - standardOutput: Send the standard output to the provided function. It is never called with an empty string.
    ///   - taskExitNotification: Send an Error? to the provided function each time the binary exits. The Error is nil when the binary ran and exited, whatever its exit status.
    ///   - taskTermination: Send the exit status and the termination reason to the provided function each time the binary exits after it has run.
    public func RunProces(
        binName: String,
        withRetry: Bool = false,
        retryDelay: TimeInterval = ProcessManager.defaultRetryDelay,
        standardOutput: @escaping (String) -> Void  = { _ in },
        taskExitNotification: @escaping (Error?) -> Void  = { _ in },
        taskTermination: @escaping (Int32, Process.TerminationReason) -> Void = { _, _ in }
    ) async {
        await RunProces(
            binURL: Bundle.main.url(forResource: binName, withExtension: nil),
            withRetry: withRetry,
            retryDelay: retryDelay,
            standardOutput: standardOutput,
            taskExitNotification: taskExitNotification,
            taskTermination: taskTermination
        )
    }
    
    /// Run the bundled binary.
    /// - Parameters:
    ///   - binURL: The URL? of the bundled binary to run.
    ///   - withRetry: Restart the binary if it exits or cannot start.
    ///   - retryDelay: The pause, in seconds, before each restart.
    ///   - standardOutput: Send the standard output to the provided function. It is never called with an empty string.
    ///   - taskExitNotification: Send an Error? to the provided function each time the binary exits. The Error is nil when the binary ran and exited, whatever its exit status.
    ///   - taskTermination: Send the exit status and the termination reason to the provided function each time the binary exits after it has run.
    public func RunProces(
        binURL: URL?,
        withRetry: Bool = false,
        retryDelay: TimeInterval = ProcessManager.defaultRetryDelay,
        standardOutput: @escaping (String) -> Void  = { _ in },
        taskExitNotification: @escaping (Error?) -> Void  = { _ in },
        taskTermination: @escaping (Int32, Process.TerminationReason) -> Void = { _, _ in }
     ) async {
        var isFirstRun = true
        while !self.isCancelled {
            if !isFirstRun {
                if !withRetry {
                    return
                }

                // Pause before a restart, so that a binary which cannot start or which exits at once is not restarted in a tight loop.
                if retryDelay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
                }
                if self.isCancelled {
                    return
                }
            }
            isFirstRun = false

            self.runTask(
                binURL: binURL,
                standardOutput: standardOutput,
                taskExitNotification: taskExitNotification,
                taskTermination: taskTermination
            )
        }
    }
    
    private func runTask(
        binURL: URL?,
        standardOutput: @escaping (String) -> Void  = { _ in },
        taskExitNotification: @escaping (Error?) -> Void  = { _ in },
        taskTermination: @escaping (Int32, Process.TerminationReason) -> Void = { _, _ in }
    ) {
        // Stream output to results
        let pipe = Pipe()
        let outHandle = pipe.fileHandleForReading
        outHandle.readabilityHandler = { handle in
            let data = handle.availableData

            // Empty data means the end of the output. Remove the handler, which would otherwise be called again and again.
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let line = String(data: data, encoding: .utf8) {
                standardOutput(line)
            }
        }
        defer { 
            do {
                try pipe.fileHandleForReading.close()
            } catch {
                print("task pipe exit error:", error)
            }
        }
        
        // Create process
        self.task = Process()
        // Terminate only a running process. Process raises an exception for a process that has not been launched, as when the binary cannot start.
        defer {
            if self.task.isRunning {
                self.task.terminate()
            }
        }
        
        // Redirect stdout to our pipe
        self.task.standardOutput = pipe
        guard binURL != nil else {
            taskExitNotification(ProcessManagerError.executableNotFound)
            return
        }
        self.task.executableURL = binURL!
        self.task.arguments = self.arguments
        
        // Run the task
        do {
            try self.task.run()
        } catch {
            taskExitNotification(error)
            return
        }
        
        // Wait until done
        self.task.waitUntilExit()
        let status = self.task.terminationStatus
        let reason = self.task.terminationReason
        DispatchQueue.main.async {
            taskTermination(status, reason)
            taskExitNotification(nil)
        }
    }
}
    
#endif
