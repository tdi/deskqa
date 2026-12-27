import Foundation

/// What must be put back when this program ends, also by ctrl+c or because nobody reads its output any more.
enum Cleanup {
    nonisolated(unsafe) private static var tasks: [() -> Void] = []
    nonisolated(unsafe) private static var sources: [any DispatchSourceSignal] = []

    static func atEnd(_ task: @escaping () -> Void) {
        if tasks.isEmpty {
            atexit { Cleanup.run() }
            for number in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] {
                signal(number, SIG_IGN)   // the source gets it instead
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler {
                    Cleanup.run()
                    _exit(128 + number)
                }
                source.resume()
                sources.append(source)
            }
        }
        tasks.append(task)
    }

    /// Once: after ctrl+c the steps fail for want of a browser, and must not end the program first with a code of their own.
    private static func run() {
        once.lock()
        tasks.forEach { $0() }
    }
    private static let once = NSLock()
}
