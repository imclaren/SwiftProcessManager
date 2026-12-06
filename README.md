# SwiftProcessManager

SwiftProcessManager is a Swift package for macOS that runs a binary, such
as a Go program bundled inside an app, with Foundation's `Process`. It
passes the binary its arguments, can write data to the binary's standard
input, sends the binary's standard output to a function, reports each
exit, and can restart the binary whenever it exits. It also provides three
helpers for apps that run such a binary. They check for a free TCP port,
give the machine's architecture, and terminate a second copy of the app.

> **Designed for macOS 12, for older Intel Macs that cannot be upgraded
> past it.** Apple ended macOS updates for many Intel Macs at macOS 12. The
> package requires macOS 10.15 or later, so it runs there. It carries the key with which
> [imclaren/SwiftPollManager](https://github.com/imclaren/SwiftPollManager)
> encrypts its messages to the binary over the binary's standard input, so
> that the key never appears among the binary's arguments. It has no
> cryptography of its own.
>
> **For new apps, use [vero](https://github.com/imclaren/vero) instead.**
> vero's native front end talks to its Go worker over a pipe, so the
> messages never leave the two processes and need no encryption. This
> package is maintained as part of an example of post-quantum encryption
> between a SwiftUI app and a Go program on macOS 12.

## Purpose

An app that bundles a helper binary has to start it, read what it prints,
and start it again if it stops. `ProcessManager` does this in one call,
`RunProces`, which runs the binary and, if asked, restarts it each time it
exits until `cancel` is called.

- `addArgument` adds an argument, either as it is or in the form
  `-key=value`.
- `addPIDAsArgument` adds the app's process identifier in the form
  `-key=PID`, so that the binary can exit when the app exits.
- `RunProces` runs the binary. With `standardInput`, it writes the data
  given to the binary's standard input each time the binary starts, and
  then closes the standard input, so that the binary reads the data and
  then the end of the file. Without it, the binary inherits the app's
  standard input. `RunProces` calls `standardOutput` with the output,
  `taskExitNotification` each time it exits or cannot start, and
  `taskTermination` with the exit status and the termination reason each
  time it exits after it has run. With `withRetry`, it waits `retryDelay`
  seconds (one second unless set) before each restart, so a binary that
  cannot start or that exits at once is not restarted in a tight loop.
- `terminateCurrentTask` stops the running binary. With `withRetry`, the
  binary then starts again.
- `cancel` stops the binary and prevents any restart.

The helpers are the following:

- `RandomOpenPort(_:)` returns a random port in a range that can be bound
  at the moment of the check, and `IsOpenPort(_:)` checks one port;
- `SystemArchitecture()` returns the machine's architecture, such as
  `arm64` or `x86_64`, so that the app can choose the binary built for it;
- `ExitAppIfAlreadyOpen()` terminates the app if another copy with the same
  bundle identifier is running.

The package is used by
[imclaren/SwiftWebSocketManager](https://github.com/imclaren/SwiftWebSocketManager)
and [imclaren/SwiftPollManager](https://github.com/imclaren/SwiftPollManager).

## When to use it and when not to

Use it when all of the following are true:

- the app runs on macOS;
- the binary should run for as long as the app, and be restarted if it
  stops;
- the app needs the binary's standard output as text, for example to read
  a ready message that the binary prints.

Use `standardInput` to give the binary a secret, such as a key or a
token. Other users of the Mac can read a process's arguments with `ps`,
but they cannot read the data in a pipe between two processes.

Do not use it in these cases:

- **iOS or another platform without `Process`.** `ProcessManager` and
  `ExitAppIfAlreadyOpen` are compiled only on macOS.
- **The app needs standard error.** The package does not capture it.
- **The binary runs briefly and its output must be read whole.** Use
  `Process` directly, and read the output after the binary exits.

## Installation

Add the package with Swift Package Manager. In Xcode, choose File, then
Add Package Dependencies, and enter the following URL.

    https://github.com/imclaren/SwiftProcessManager

In `Package.swift`, add the following dependency, and add
`"SwiftProcessManager"` to the target's dependencies.

```swift
.package(url: "https://github.com/imclaren/SwiftProcessManager", branch: "main")
```

The package declares macOS 10.15 or later and has no dependencies.
`standardInput` is a new parameter with a default value, so code written
for earlier versions of the package compiles without change.

## Usage

The following example runs a bundled binary, writes a line of JSON to its
standard input each time it starts, restarts it whenever it exits, and
stops restarting if the binary cannot be started.

```swift
import SwiftProcessManager

let processManager = ProcessManager()
processManager.addPIDAsArgument("pid")
processManager.addArgument("port", value: RandomOpenPort(8001..<9000))

await processManager.RunProces(
    binURL: Bundle.main.url(forResource: "bundled-binary", withExtension: nil),
    withRetry: true,
    standardInput: Data("{\"token\":\"secret\"}\n".utf8),
    standardOutput: { output in
        print(output)
    },
    taskExitNotification: { err in
        if let err = err {
            // The binary could not be started, so stop retrying.
            processManager.cancel()
            print(err)
        }
    },
    taskTermination: { status, reason in
        print("The binary exited with status \(status).")
    }
)
```

`RunProces(binName:...)` does the same for a binary named in the app's
main bundle. `RunProces` returns only when the binary has exited and will
not be restarted.

## Testing

Build the package and run the tests with the following commands.

    swift build
    swift test

The tests run `/bin/sh` to check the output and the exit status, and run
a binary that does not exist to check that restarts pause and that
`cancel` stops them. Other tests check that the data given as
`standardInput` reaches the binary whole, followed by the end of the file,
including 1 MiB of data, which is larger than the buffer of a pipe. They
also check that the data is written again on each restart, and that a
binary which exits without reading its standard input does not stop the
app with `SIGPIPE`.

## Limitations

- **`RunProces` blocks its thread.** It waits for the binary with
  `waitUntilExit`, so the thread that runs it, which is one of Swift's
  shared threads when it is called from a task, is held for as long as the
  binary runs.
- **Output arrives in chunks, not lines.** `standardOutput` receives
  whatever the pipe holds, which can be part of a line or several lines.
  It is never called with an empty string.
- **`taskExitNotification` is called on different queues.** It is called
  on the main queue after an exit, and on the calling thread when the
  binary cannot be started.
- **Standard error is not captured.** The binary inherits the app's
  standard error.
- **A binary that does not read its standard input can hold
  `RunProces`.** `RunProces` writes the data before it waits for the
  binary, and the write blocks while the pipe is full. When the data is
  larger than the buffer of the pipe, a binary that neither reads it nor
  exits holds `RunProces` until `terminateCurrentTask` or `cancel` stops
  the binary.
- **Data that the binary does not read is lost without an error.** If the
  binary closes its standard input or exits before it has read all the
  data, the rest is discarded, and only the exit is reported.
- **The standard input is closed after the data.** A binary that reads
  further commands from its standard input receives the end of the file,
  so `standardInput` cannot be used for a conversation with the binary.
- **A cancelled manager cannot run again.** `cancel` cannot be undone, so a
  new `ProcessManager` is needed after it.
- **Arguments accumulate.** There is no way to remove an argument, and the
  same arguments are passed on each restart.
- **A free port can be taken before the binary binds it.** `IsOpenPort`
  binds the port on all interfaces, listens, and closes it. Another program
  can take the port between the check and the binary's use of it.
  `RandomOpenPort` loops without end if no port in the range is free.
- **The package has been tested only on macOS 27 on Apple silicon.** It
  has not been run on macOS 12 or on an Intel Mac, which are the systems
  for which SwiftPollManager uses it.
- **`ExitAppIfAlreadyOpen` needs a bundle identifier.** It stops the
  program with a forced unwrapping error when `Bundle.main` has no bundle
  identifier, as in a command-line tool.

## Licence

The package is released under the MIT licence. The terms are in
[LICENSE](LICENSE).
