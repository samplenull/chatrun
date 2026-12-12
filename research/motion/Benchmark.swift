

// Compiled only in bench.sh's temporary package. All scripts below are fixed fixtures.
private var probeDefaults: UserDefaults { Probe.preferences }
private var probeBoard: NSPasteboard { Probe.board }

private final class Probe: NSObject {
    static let suite = "ChatRun-probe-" + UUID().uuidString
    static let preferences = UserDefaults(suiteName: suite)!
    static let board = NSPasteboard.withUniqueName()
    let mode = CommandLine.arguments[1]
    let iteration = CommandLine.arguments[2]
    let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MOTION_DIR"]!)
    func serverTime() -> Double? {
        guard let pid = ProcessInfo.processInfo.environment["SERVER_PID"], Int(pid) != nil else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-p", pid, "-o", "time="]
        process.standardOutput = pipe
        do { try process.run() } catch { return nil }
        let time = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let parts = time.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").compactMap { Double($0) }
        return parts.isEmpty ? nil : parts.reduce(0) { $0 * 60 + $1 }
    }
    var submission = [Double]()
    var previous = 0.0
    var frames = [Double]()
    var first = 0.0
    var start = 0.0
    var link: CADisplayLink?
    var now: Double { CACurrentMediaTime() }
    @objc func tick() {
        let t = now
        if previous > 0 { frames.append((t - previous) * 1000) }
        previous = t
    }
    func report(_ name: String, _ series: [Double]) {
        let s = series.sorted()
        guard !s.isEmpty else { return }
        func at(_ q: Double) -> String { String(format: "%.3f", s[Int(ceil(q*Double(s.count))) - 1]) }
        print(mode, "samples", name, s.map { String(format: "%.3f", $0) }.joined(separator: ","))
        print(mode, name, "n", s.count, "p50", at(0.5), "p95", at(0.95), "max", at(1))
    }
    func usage() -> rusage_info_v6 {
        var u = rusage_info_v6()
        let rc = withUnsafeMutablePointer(to: &u) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
        }
        precondition(rc == 0)
        return u
    }
    func resources(_ name: String, _ old: rusage_info_v6, _ time: Double) {
        let u = usage()
        var ratio = mach_timebase_info_data_t()
        mach_timebase_info(&ratio)
        let cpu = Double(u.ri_user_time + u.ri_system_time - old.ri_user_time - old.ri_system_time)
            * Double(ratio.numer) / Double(ratio.denom) / 1e6
        print(mode, name, "wall_s", now - time, "cpu_ms", cpu, "peak_MiB", Double(u.ri_lifetime_max_phys_footprint)/1048576,
              "interrupts", u.ri_interrupt_wkups - old.ri_interrupt_wkups,
              "idle_wakes", u.ri_pkg_idle_wkups - old.ri_pkg_idle_wkups,
              "energy_mJ", Double(u.ri_energy_nj - old.ri_energy_nj) / 1e6)
    }
}

private extension AppDelegate {
    func startProbe() {
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await self.exercise() }
            catch { print("ERROR", error); exit(1) }
            Probe.board.releaseGlobally()
            probeDefaults.removePersistentDomain(forName: Probe.suite)
            exit(0)
        }
    }

    @MainActor func exercise() async throws {
        let p = Probe()
        setbuf(stdout, nil)
        let root = p.home.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try RunStore(directory: root)
        runStore = store
        let expected = try Context.inspect(root.path)
        probeDefaults.setVolatileDomain(["effects": p.mode != "off",
            "batch": p.mode == "sweep" ? "Light sweep" : "Aurora · Metal"], forName: UserDefaults.argumentDomain)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        func pause(_ ms: UInt64) async throws { try await Task.sleep(nanoseconds: ms * 1_000_000) }
        func captureTime(_ s: String) -> Double {
            probeBoard.clearContents()
            probeBoard.setString(s, forType: .string)
            let t = p.now
            capture(nil)
            workspace!.displayIfNeeded()
            CATransaction.flush()
            precondition(input.editor.isEditable && workspace?.firstResponder === input.editor)
            return (p.now - t) * 1000
        }
        func screenshot(_ label: String) throws {
            guard p.iteration == "1", let view = workspace?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: p.home.appendingPathComponent("\(p.mode)-\(label).png"))
        }

        let unit = "printf '%s' \"$file\" # compile module\n"
        let small = String(repeating: unit, count: 1024/unit.utf8.count)
        p.report("cold", [captureTime(small)])
        let window = workspace!
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1080, height: 610)), display: true)
        try await pause(300)
        for kb in [1,60] {
            let text = String(repeating: unit, count: kb * 1024 / unit.utf8.count)
            var warm = [Double](), edits = [Double]()
            for _ in 0..<10 {
                window.orderOut(nil)
                updateElapsedTimer()
                warm.append(captureTime(text))
                try await pause(35)
                let t = p.now
                input.editor.insertText("#", replacementRange: NSRange(location: 0, length: 0))
                window.displayIfNeeded()
                CATransaction.flush()
                edits.append((p.now - t) * 1000)
                precondition(input.editor.string == "#" + text)
                try await pause(25)
            }
            p.report("warm\(kb)", warm)
            p.report("edit\(kb)", edits)
        }
        _ = captureTime("printf 'café 🧪 日本語'")
        input.editor.insertText("a", replacementRange: NSRange(location: 0, length: 0))
        input.editor.undoManager?.undo()
        precondition(input.editor.string == "printf 'café 🧪 日本語'")
        runner = ShellRunner(store: store) { [weak self] event in
            DispatchQueue.main.async {
                guard let self else { return }
                if case .rejected(let reason) = event { print(reason); exit(2) }
                let t = p.now
                self.handleRunEvent(event)
                if p.link != nil {
                    window.displayIfNeeded()
                    CATransaction.flush()
                    p.submission.append((p.now - t) * 1000)
                }
                if p.first == 0, !self.currentData.isEmpty, window.isVisible {
                    window.displayIfNeeded()
                    CATransaction.flush()
                    p.first = (p.now - p.start) * 1000
                }
            }
        }
        let stream = #"""
        for n in {1..25}; do
          for i in {1..200}; do
            printf '\033[36m[%04d/5000]\033[0m Compiling module %d · café\n' "$(( (n-1)*200 + i ))" "$i"
          done
          sleep 0.06
        done
        printf '\033[31mRunner.swift:87:12: error: failed 🧪\033[0m\n'
        exit 1
        """#
        let burst = "for i in {1..5000}; do printf '%s compiler output\\n' \"$i\"; done"
        var first = [Double](), copies = [Double]()
        for fixture in ["stream","burst","unicode","cancel","hidden"] {
            let script: String
            switch fixture {
            case "stream": script = stream
            case "burst": script = burst
            case "unicode": script = "printf '%090000d\\n' 1; printf '👨‍👩‍👧‍👦 中文 é\\n'"
            case "cancel": script = "printf 'before stop\\n'; sleep 5"
            default: script = "for i in {1..15}; do printf '%s\\n' \"$i\"; sleep 0.08; done"
            }
            _ = captureTime(script)
            chosen = root.path
            try await pause(100)
            p.first = 0
            if fixture == "stream" {
                p.link = window.contentView!.displayLink(target: p, selector: #selector(Probe.tick))
                p.link?.add(to: .main, forMode: .common)
            }
            let server = fixture == "stream" ? p.serverTime() : nil
            let usage = p.usage()
            p.start = p.now
            beginRun(runner!, script: script, expected: expected)
            if fixture == "hidden" { window.orderOut(nil); updateElapsedTimer() }
            if fixture == "cancel" { try await pause(350); stopCommand(nil) }
            while running {
                guard p.now - p.start < 20 else { stopCommand(nil); throw ContextError("fixture timeout") }
                try await pause(20)
            }
            p.resources(fixture, usage, p.start)
            #if !BASELINE_WORKSPACE
            if fixture == "stream", ProcessInfo.processInfo.environment["FORCE_VISIBLE"] == "1",
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                precondition((motion!.batches > 0) == motion!.enabled)
            }
            #endif
            if fixture == "stream" {
                p.link?.invalidate()
                p.link = nil
                if let server, let after = p.serverTime() { print(p.mode, "WindowServer_s", after - server) }
                print(p.mode, "occlusion", window.occlusionState.contains(.visible), "reduceMotion", NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                p.report("submission", p.submission)
                p.report("frameIntervals", p.frames)
                if !p.frames.isEmpty { print(p.mode, "intervalsOver25ms", p.frames.filter { $0 > 25 }.count) }
                #if !BASELINE_WORKSPACE
                print(p.mode, "bursts", motion!.batches, "GPU bake ms", motion!.flight?.gpuMS ?? -1,
                      "style", motion!.batch.rawValue, "enabled", motion!.enabled)
                if let frames = motion!.flight?.images, p.iteration == "1" {
                    try NSBitmapImageRep(cgImage: frames[10]).representation(using: .png, properties: [:])?
                        .write(to: p.home.appendingPathComponent("ribbon.png"))
                }
                #endif
                try await pause(400)
                try screenshot("result")
            }
            if fixture == "hidden" { precondition(!window.isVisible); showWorkspace() }
            else { first.append(p.first); print(p.mode, "first", fixture, p.first) }
            guard let record = currentRecord else { throw ContextError("Missing result") }
            let status: RunRecord.Status = fixture == "stream" ? .failed : fixture == "cancel" ? .cancelled : .succeeded
            precondition(record.status == status && (fixture != "stream" || currentTruncated))
            let raw = try store.rawOutput(record.id)
            precondition(currentData == Data(raw.suffix(RunStore.previewLimit)))
            if fixture == "unicode" { precondition(output.editor.string.contains("👨‍👩‍👧‍👦 中文")) }
            copyRawOutput(nil)
            while rawCopyInProgress { try await pause(1) }
            precondition(probeBoard.string(forType: .string)?.utf8.elementsEqual(raw) == true)
            if fixture == "stream" {
                outputMode.selectedSegment = 1
                changeOutputMode(outputMode)
                while compactTask != nil { try await pause(2) }
                let reference = try CompactOutput(file: store.logURL(record.id), runID: record.id)
                precondition(compactOutput?.text == reference.text)
                try screenshot("compact")
            }
            let expectedBody = try store.report(record, compact: showingCompact ? compactOutput : nil)
            previousApp = nil
            let t = p.now
            copyAndClose(nil)
            while rawCopyInProgress { try await pause(1) }
            copies.append((p.now - t)*1000)
            precondition(probeBoard.string(forType: .string)?.utf8.elementsEqual(expectedBody.utf8) == true)
        }
        p.report("firstVisible", first)
        p.report("copy", copies)

        // Tail following is independent of motion and restarts for each command.
        showWorkspace()
        let lines = String(repeating: "scrollback fixture\n", count: 500)
        let clip = output.editor.enclosingScrollView!.contentView
        func atTail() -> Bool { clip.documentRect.maxY - clip.bounds.maxY <= 4 }
        func publish(_ value: String) {
            output.display(OutputAppearance.attributed(Data(value.utf8), truncated: false, fontSize: 15))
        }
        output.streaming = true
        output.resetTailFollow()
        publish(lines)
        precondition(atTail() && clip.bounds.origin.y > 0, "Initial output must follow the tail")
        publish(lines + "first append\n")
        precondition(atTail(), "Streaming output must remain at the tail")

        // Scroll away without selecting. Then select and append again.
        output.editor.scrollToBeginningOfDocument(nil)
        output.editor.setSelectedRange(NSRange(location: 0, length: 0))
        let top = clip.bounds.origin
        publish(lines + "first append\nsecond append\n")
        precondition(clip.bounds.origin == top && !atTail(), "Manual scroll must pause following")
        output.editor.setSelectedRange(NSRange(location: 2, length: 5))
        let origin = output.editor.visibleRect.origin
        publish(lines + "first append\nsecond append\nend\n")
        precondition(output.editor.visibleRect.origin == origin && output.editor.selectedRange() == NSRange(location: 2, length: 5))

        // Returning to the bottom re-enables following; a rerun resets even a
        // selected, scrolled-back previous result.
        output.editor.setSelectedRange(NSRange(location: 0, length: 0))
        output.editor.scrollToEndOfDocument(nil)
        precondition(atTail(), "End of document must be reachable")
        publish(lines + "first append\nsecond append\nend\nresumed\n")
        precondition(atTail(), "Following must resume at the bottom")
        output.editor.scrollToBeginningOfDocument(nil)
        output.editor.setSelectedRange(NSRange(location: 2, length: 5))
        publish("")
        output.resetTailFollow()
        publish(lines)
        precondition(atTail() && output.editor.selectedRange().length == 0, "A fresh run must reset following")
        output.streaming = false
        for hidden in [false,true] {
            if hidden { window.orderOut(nil); updateElapsedTimer() }
            try await pause(450)
            let before = p.usage(), t = p.now
            try await pause(2000)
            p.resources(hidden ? "hiddenIdle" : "idle", before, t)
        }
        #if !BASELINE_WORKSPACE
        // Exercise every menu path with no shell or fake execution state.
        showWorkspace()
        if let lab = motion {
            let body = output.editor.string
            let selected = output.editor.selectedRange()
            for style in MotionLab.Batch.allCases {
                let menu = lab.menu(sampleAllowed: false)
                let i = menu.items.firstIndex { ($0.representedObject as? String) == style.rawValue }!
                menu.performActionForItem(at: i)
                precondition(lab.batch == style && lab.enabled)
                precondition(probeDefaults.persistentDomain(forName: Probe.suite)?["batch"] as? String == style.rawValue,
                             "Selected effect must be persisted")
            }
            let menu = lab.menu(sampleAllowed: false)
            menu.performActionForItem(at: 0)
            precondition(!lab.enabled && output.editor.string == body && output.editor.selectedRange() == selected)
        }
        window.orderOut(nil)
        updateElapsedTimer()
        #endif
        print(p.mode, "PASS")
    }
}
