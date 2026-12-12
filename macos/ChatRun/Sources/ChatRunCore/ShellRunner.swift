import Foundation
import Darwin
import RunPOSIX

public final class ShellRunner {
    public enum Event {
        case update(RunRecord, Data, Bool)
        case rejected(String)
    }

    private final class Session {
        var record: RunRecord
        let start = ProcessInfo.processInfo.systemUptime
        var pid: pid_t = 0
        var fd: Int32 = -1
        var source: DispatchSourceRead?
        var log: FileHandle?
        var preview = Data()
        var truncated = false
        var eof = false
        var exited = false
        var waitFailed = false
        var cancelling = false
        var escalated = false
        var publicationPending = false
        var issue: String?
        init(_ record: RunRecord) { self.record = record }
    }

    private let queue = DispatchQueue(label: "chatrun.runner", qos: .userInitiated)
    private let store: RunStore
    private let notify: (Event) -> Void
    private var session: Session?

    public init(store: RunStore, notify: @escaping (Event) -> Void) {
        self.store = store
        self.notify = notify
    }

    // Resolve using the same registry snapshot and compare to the UI's exact target.
    // The caller must already have explicitly confirmed any advisory format warning.
    public func start(script: String, expected: Target, projects: [String: Project], chosen: String?) {
        queue.async {
            guard self.session == nil else { self.notify(.rejected("A run is already active.")); return }
            do {
                let headers = try Headers.parse(script)
                let resolved = try Context.resolve(headers, projects: projects, chosen: chosen)
                guard resolved == expected else { throw ContextError("Execution context changed. Review the resolved directory again.") }
                try Context.validateScript(script)
                let record = try self.store.create(script: script, target: resolved, project: headers.project)
                let run = Session(record)
                self.session = run
                self.publish(run)
                do {
                    run.log = try FileHandle(forWritingTo: self.store.logURL(record.id))
                    // Last check immediately before the atomic child cwd setup.
                    try Context.revalidate(resolved)
                    let environment = Context.cleanEnvironment.map { "\($0.key)=\($0.value)" }
                    var env: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) }
                    defer { for pointer in env { free(pointer) } }
                    guard !env.contains(where: { $0 == nil }) else { throw ContextError("Cannot allocate child environment.") }
                    env.append(nil)
                    var pid: pid_t = 0
                    var fd: Int32 = -1
                    let scriptPath = self.store.scriptURL(record.id).path
                    let rc = env.withUnsafeMutableBufferPointer { buffer in
                        cr_spawn(resolved.path, scriptPath, buffer.baseAddress, &pid, &fd)
                    }
                    guard rc == 0 else { throw ContextError("Cannot launch zsh (errno \(rc)).") }
                    run.pid = pid
                    run.fd = fd
                    run.record.status = .running
                    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.queue)
                    run.source = source
                    source.setEventHandler { [weak self, weak run] in
                        guard let self, let run else { return }
                        self.drain(run)
                    }
                    source.setCancelHandler { close(fd) }
                    source.resume()
                    DispatchQueue.global(qos: .utility).async {
                        let waitResult = cr_wait_exit(pid)
                        self.queue.async { self.childExited(run, waitResult: waitResult) }
                    }
                    do { try self.store.save(run.record) }
                    catch { self.failIO(run, "Cannot persist running state: \(error.localizedDescription)") }
                    self.publish(run)
                } catch {
                    run.issue = error.localizedDescription
                    self.finish(run, code: nil, status: .failed)
                }
            } catch { self.notify(.rejected(error.localizedDescription)) }
        }
    }

    public func stop() {
        queue.async {
            guard let run = self.session else { return }
            self.cancel(run)
        }
    }

    private func cancel(_ run: Session) {
        guard session === run, !run.cancelling, run.pid > 0, !run.waitFailed else { return }
        run.cancelling = true
        run.record.status = .cancelling
        if kill(-run.pid, SIGTERM) != 0 && errno != ESRCH {
            run.issue = "Unable to signal process group (errno \(errno))."
        }
        do { try store.save(run.record) } catch { run.issue = "Cannot persist cancellation: \(error.localizedDescription)" }
        publish(run)
        queue.asyncAfter(deadline: .now() + 2) {
            guard self.session === run, !run.waitFailed else { return }
            // Leader remains unreaped until this step, so its PID cannot be reused.
            if kill(-run.pid, SIGKILL) != 0 && errno != ESRCH {
                run.issue = "Unable to stop process group (errno \(errno))."
            }
            run.escalated = true
            self.maybeFinish(run)
        }
    }

    private func failIO(_ run: Session, _ issue: String) {
        run.issue = issue
        cancel(run)
    }

    private func drain(_ run: Session) {
        guard session === run, !run.eof else { return }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        // Bound each event so sustained stdout cannot starve Stop.
        for _ in 0..<16 {
            let count = buffer.withUnsafeMutableBytes { read(run.fd, $0.baseAddress, $0.count) }
            if count > 0 {
                let data = Data(buffer.prefix(count))
                if run.issue == nil {
                    do { try run.log?.write(contentsOf: data) }
                    catch { failIO(run, "Cannot write full output log: \(error.localizedDescription)") }
                }
                run.preview.append(data)
                if run.preview.count > RunStore.previewLimit {
                    run.preview.removeFirst(run.preview.count - RunStore.previewLimit)
                    run.truncated = true
                }
                schedulePublication(run)
            } else if count == 0 {
                closeReader(run)
                maybeFinish(run)
                return
            } else {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                failIO(run, "Cannot read child output (errno \(errno)).")
                closeReader(run)
                maybeFinish(run)
                return
            }
        }
    }

    private func closeReader(_ run: Session) {
        guard !run.eof else { return }
        run.eof = true
        run.source?.cancel()
        run.source = nil
        run.fd = -1
    }

    private func childExited(_ run: Session, waitResult: Int32) {
        guard session === run else { return }
        run.exited = true
        if waitResult != 0 {
            run.waitFailed = true
            run.issue = "Cannot confirm child exit (errno \(waitResult))."
        }
        // Usually EOF is delivered immediately. Background descendants that
        // keep stdout open must not block completion indefinitely.
        queue.asyncAfter(deadline: .now() + 2.5) {
            guard self.session === run, !run.eof else { return }
            self.drain(run)
            guard self.session === run, !run.eof else { return }
            run.issue = run.issue ?? "Output pipe remained open after shell exit; a background process may have escaped."
            self.closeReader(run)
            self.maybeFinish(run)
        }
        maybeFinish(run)
    }

    private func maybeFinish(_ run: Session) {
        guard session === run, run.exited, run.eof,
              !run.cancelling || run.escalated || run.waitFailed else { return }
        var code: Int32 = 0
        let rc = run.waitFailed ? Int32(ECHILD) : cr_reap(run.pid, &code)
        if rc != 0 { run.issue = run.issue ?? "Cannot reap child (errno \(rc))." }
        let status: RunRecord.Status = run.issue != nil || rc != 0 ? .interrupted :
            (run.cancelling ? .cancelled : (code == 0 ? .succeeded : .failed))
        finish(run, code: rc == 0 ? code : nil, status: status)
    }

    private func finish(_ run: Session, code: Int32?, status: RunRecord.Status) {
        guard session === run else { return }
        if let log = run.log {
            do { try log.close() } catch { run.issue = "Cannot close log: \(error.localizedDescription)" }
        }
        run.log = nil
        run.record.exitCode = code
        run.record.status = run.issue != nil && status == .succeeded ? .interrupted : status
        run.record.finishedAt = Date()
        run.record.duration = ProcessInfo.processInfo.systemUptime - run.start
        run.record.error = run.issue
        do { try store.save(run.record) }
        catch {
            run.record.status = .interrupted
            run.record.error = "Cannot persist final state: \(error.localizedDescription)"
        }
        session = nil
        publish(run)
    }

    private func publish(_ run: Session) { notify(.update(run.record, run.preview, run.truncated)) }

    private func schedulePublication(_ run: Session) {
        guard !run.publicationPending else { return }
        run.publicationPending = true
        queue.asyncAfter(deadline: .now() + 0.08) {
            guard self.session === run else { return }
            run.publicationPending = false
            self.publish(run)
        }
    }
}
