import Foundation
import Testing
@testable import Peekaboo

@Suite(.tags(.unit, .fast))
struct RunningBundleRelaunchHelperTests {
    @Test(arguments: [true, false])
    func `the helper opens the quoted path only after the old process exits`(processExits: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let bundleURL = directory.appendingPathComponent("Peter's \"Peekaboo App\".app")
        let openerURL = directory.appendingPathComponent("fake open")
        let outputURL = openerURL.appendingPathExtension("result")
        let openerScript = """
        #!/bin/sh
        [ "$#" -eq 1 ] || exit 2
        printf '%s' "$1" > "$0.result"
        """
        try Data(openerScript.utf8).write(to: openerURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: openerURL.path)

        let input = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }

        let helper = RunningBundleRelaunchHelper.makeProcess(
            pid: child.processIdentifier,
            bundleURL: bundleURL,
            openerPath: openerURL.path,
            timeoutSeconds: processExits ? 5 : 1)
        try helper.run()
        if processExits {
            try input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        helper.waitUntilExit()

        if processExits {
            #expect(helper.terminationStatus == 0)
            let openedPath = try String(contentsOf: outputURL, encoding: .utf8)
            #expect(openedPath == bundleURL.path)
        } else {
            #expect(helper.terminationStatus == 1)
            #expect(child.isRunning)
            #expect(!FileManager.default.fileExists(atPath: outputURL.path))
        }
    }
}
