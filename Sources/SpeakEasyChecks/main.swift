import Foundation

// Suite entry points. Each suite lives in its own file so parallel work never
// touches this one.

let only = CommandLine.arguments.dropFirst().first

func wanted(_ key: String) -> Bool { only == nil || only == key }

if wanted("cards") { CardsChecks.run() }
if wanted("layout") { LayoutChecks.run() }
if wanted("render") { RenderChecks.run() }
if wanted("protocol") { ProtocolChecks.run() }

if only != nil, !["cards", "layout", "render", "protocol"].contains(only!) {
    print("Unknown suite '\(only!)'. Available: cards, layout, render, protocol")
    exit(2)
}

checks.finish()
