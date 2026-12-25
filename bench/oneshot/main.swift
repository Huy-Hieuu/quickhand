import Engine
import Foundation

// The engine's own reader in a fresh process per call, for falsifier X1. Not part of the product.
let tree = AXTree()
let reply = Session(tree: tree, desktop: LiveDesktop(tree)).answer(Array(CommandLine.arguments.dropFirst()), client: "oneshot")
print(reply.text)
if !reply.ok { exit(1) }
