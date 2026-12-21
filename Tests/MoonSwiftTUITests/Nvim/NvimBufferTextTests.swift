// File: Tests/MoonSwiftTUITests/Nvim/NvimBufferTextTests.swift
// Location: Tests/MoonSwiftTUITests/Nvim/
// Role: Opening a fragment in nvim and saving it unchanged must not change the
//       text, and queued notifications must complete on a closed connection.

import Foundation
import Testing

@testable import MoonSwiftCore
@testable import MoonSwiftTUI

@Suite("Nvim buffer text round trip (issue #26)")
struct NvimBufferTextTests {

    @Test(
        "a structured fragment comes back exactly",
        arguments: ["", "return 1", "return 1\n", "a = 1\n\nreturn a\n\n"])
    func structuredIsExact(code: String) {
        let fragment = makeStructuredFragment(code: code)
        let lines = NvimBufferText.lines(for: fragment)
        #expect(NvimBufferText.text(from: lines, for: fragment) == code)
    }

    @Test("a whole file has no phantom last line and keeps its final newline")
    func wholeFileKeepsFinalNewline() {
        let fragment = makeLuaFragment()  // code: "return 1\n"
        let lines = NvimBufferText.lines(for: fragment)
        #expect(lines == ["return 1"])
        #expect(NvimBufferText.text(from: lines, for: fragment) == "return 1\n")
    }

    @Test("a queued notification completes even after the connection closed")
    func completionRunsAfterClose() async {
        let pair = FakePipePair()
        let rpc = NvimRPCClient()
        await rpc.attachPipes(stdin: pair.stdinPipe, stdout: pair.stdoutPipe)
        pair.teardown(rpc: rpc)

        // Otherwise `.nvimDetached` is never posted and the pane stays open.
        await withCheckedContinuation { done in
            rpc.enqueueNotify(method: "nvim_command", params: [.string("qa!")]) { done.resume() }
        }
    }
}
