import Foundation
import SupvanCore

public struct AccountedPrintFailure: Error, CustomStringConvertible {
    public let confirmed: Int
    public let total: Int
    public let underlying: Error

    public var description: String {
        "\(underlying) This job confirmed \(confirmed) of \(total) labels. Check the output before reprinting."
    }
}

public enum AccountedPrint {
    /// Pass the live physical peripheral ID, or nil for a simulated job. The caller
    /// owns staging/confirmation. Each invocation executes the supplied job once.
    /// Storage errors go to the warning channel, independently of the print result.
    @discardableResult
    public static func send(_ job: PrintJob, using driver: E11Driver, printer: UUID?,
                            store: PrintUsageStore = .applicationDefault,
                            warning: (String) -> Void = { _ in },
                            progress: (@Sendable (PrintProgress) -> Void)? = nil) async throws -> Int {
        let physicalPrinter = driver.channel.transport is SimulatedPrinter ? nil : printer
        var roll = UsageRoll(kind: job.tape, tag: nil)
        if physicalPrinter != nil {
            let stock = try await TapePreflight.read(using: driver)
            if let error = stock.status.errors.first { throw E11Error.device(error) }
            if stock.status.busy || stock.status.printing || stock.status.bufferFull { throw E11Error.busy }
            let preflight = TapePreflight(selected: job.tape, detected: stock.tape?.kind)
            if let problem = preflight.problem(for: job.tape) { throw E11Error.device(problem) }
            roll = UsageRoll(kind: job.tape, tag: stock.tape?.uuid)
        }

        let run = UUID()
        let total = job.pages.count * max(1, job.copies)
        var confirmed = 0
        var storageError: Error?
        func checkpoint(_ count: Int) {
            confirmed = count
            guard let printer = physicalPrinter else { return }
            do {
                try store.update {
                    $0.record(printer: printer, roll: roll, run: run, completed: count, lengthMM: job.labelLengthMM)
                }
                storageError = nil
            } catch { storageError = error }
        }
        defer {
            if let error = storageError {
                warning("The printer confirmed \(confirmed) of \(total) labels. The usage ledger could not save the latest count. \(error.localizedDescription)")
            }
        }

        do {
            let collated = driver.profile == .g15
            try await driver.print(job, progress: progress, eSeriesCopyConfirmed: checkpoint)
            if collated {
                let status = try await driver.status()
                if let error = status.errors.first { throw E11Error.device(error) }
                guard !status.printing, !status.busy, !status.bufferFull else {
                    throw E11Error.device("The printer still reports a job in progress.")
                }
                checkpoint(total)
            }
        } catch {
            throw AccountedPrintFailure(confirmed: confirmed, total: total, underlying: error)
        }
        return confirmed
    }
}
