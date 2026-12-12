"""Additional Apple cases, written after freezing the grouping rules."""
from cases import Case, scenario


def checks():
    yield scenario("resolution", [
        "Resolve Package Graph",
        "Fetching https://example.invalid/Kit",
        "Dependencies could not be resolved because root depends on 'widgets' 2.0.0.",
        "'widgets' 2.0.0 depends on 'kit' 1.0.0..<2.0.0.",
        "Root depends on 'kit' 3.0.0.",
        "xcodebuild: error: Could not resolve package dependencies:",
        "  dependency graph is unresolvable",
    ], [3, 4, 5, 6], [1], [[3, 4, 5, 6]])

    yield scenario("provisioning", [
        "GatherProvisioningInputs",
        "Demo.xcodeproj: error: No profiles for 'org.example.Demo' were found: Xcode couldn't find any iOS App Development provisioning profiles matching 'org.example.Demo'. (in target 'Demo' from project 'Demo')",
        "    Automatic signing is disabled and unable to generate a profile.",
        "Demo.xcodeproj: error: Signing for 'Widget' requires a development team. (in target 'Widget' from project 'Demo')",
        "** BUILD FAILED **",
    ], [2, 4, 5], [3], [[2, 3, 4]])

    yield scenario("preview", [
        "SwiftCompile normal arm64 Widget.swift (in target 'Widget' from project 'Demo')",
        "Widget.swift:21:17: warning: variable 'items' was never mutated; consider changing to 'let' constant",
        "    var items = catalog.all",
        "    ~~~ ^",
        "    let",
        "note: Disabling previews because SWIFT_OPTIMIZATION_LEVEL=-O",
        "Touch Demo.app (in target 'Demo' from project 'Demo')",
        "** BUILD SUCCEEDED **",
    ], [2, 8], [5, 6], [[2, 3, 4, 5]], failed=False, suffix=[])

    yield scenario("crash", [
        "Test Case '-[DemoUITests.Checkout testSubmit]' started.",
        "Simulator: iPhone 16 Pro, iOS 18.2",
        "Demo(4242) malloc: double free for ptr 0x00000000",
        "Process terminated due to signal 6",
        "Restarting after unexpected exit, crash, or test timeout",
        "Test session results, code coverage, and logs:",
        "    /tmp/Checkout.xcresult",
        "** TEST FAILED **",
    ], [1, 3, 4, 8], [2, 5, 7], [[1, 2, 3, 4, 5]])


def large_build():
    lines = [f"SwiftCompile normal arm64 Compiling File{i}.swift (in target 'Demo' from project 'Demo')"
             for i in range(12500)]
    lines[2690:2694] = [
        "Sources/Profile.swift:32:9: error: cannot find 'account' in scope",
        "    account.refresh()",
        "    ^~~~~~~",
        "    context: ProfileView",
    ]
    lines.append("** BUILD FAILED **")
    return Case("large-build", ("\n".join(lines) + "\n").encode(), True,
                [[2691], [12501]], [], [[2691, 2692, 2693, 2694]])


def verbose_checks():
    # Replace the 100 progress rows in place, preserving labels. Add a long export phase.
    for case in checks():
        rows = case.raw.decode().splitlines()
        rows[:100] = [f"SwiftCompile normal arm64 Compiling File{i}.swift (in target 'Demo' from project 'Demo')"
                      for i in range(100)]
        rows.extend(f"Saving test artifact {i} to local storage" for i in range(1800))
        yield Case(case.name + "-verbose", ("\n".join(rows) + "\n").encode(),
                   case.failed, case.critical, case.useful, case.context)


def numeric_control():
    rows = [f"probe {i} returned HTTP 200" for i in range(500)]
    rows[340] = "probe 340 returned HTTP 503"
    return Case("numeric", ("\n".join(rows) + "\n").encode(), True, [[341]], [], [])
