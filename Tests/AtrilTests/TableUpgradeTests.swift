import CoreGraphics
import Foundation
import PencilKit
import SwiftData
import SwiftUI
import Testing
@testable import Atril

struct ConditionTests {
    @Test func conditionsTickAtTheStartOfTheirOwnTurn() {
        var combat = Combat()
        let first = Combatant(name: "Lucía", initiative: 70)
        let goblin = Combatant(name: "Goblin", initiative: 40)
        combat.add([first, goblin])
        combat.addCondition(CombatCondition(name: "Aturdido", turns: 1), to: goblin.id)
        combat.addCondition(CombatCondition(name: "Envenenado", turns: 2), to: goblin.id)
        combat.addCondition(CombatCondition(name: "Derribado"), to: goblin.id)

        combat.next()
        #expect(combat.current?.name == "Goblin")
        #expect(combat.expired == ["Aturdido"])
        #expect(combat.current?.conditions.map(\.name) == ["Envenenado", "Derribado"])
        #expect(combat.current?.conditions.first?.turns == 1)

        combat.next()
        #expect(combat.expired.isEmpty, "El turno de otro no descuenta los estados del goblin")
        combat.next()
        #expect(combat.expired == ["Envenenado"])
        #expect(combat.current?.conditions.map(\.name) == ["Derribado"])
    }

    @Test func applyingAConditionAgainRenewsIt() {
        var combat = Combat()
        let goblin = Combatant(name: "Goblin", initiative: 10)
        combat.add([goblin])
        combat.addCondition(CombatCondition(name: "Asustado", turns: 1), to: goblin.id)
        combat.addCondition(CombatCondition(name: "Asustado", turns: 3), to: goblin.id)
        #expect(combat.combatants[0].conditions.count == 1)
        #expect(combat.combatants[0].conditions[0].turns == 3)
        combat.removeCondition(combat.combatants[0].conditions[0].id, from: goblin.id)
        #expect(combat.combatants[0].conditions.isEmpty)
    }

    @Test func combatsSavedByOlderVersionsStillOpen() throws {
        let json = #"{"combatants":[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","name":"Goblin","initiative":12,"hp":7,"hpMax":7,"conditions":["Derribado"]}],"round":2,"turn":0}"#
        let combat = try JSONDecoder().decode(Combat.self, from: Data(json.utf8))
        #expect(combat.round == 2)
        #expect(combat.combatants[0].conditions.first?.name == "Derribado")
        #expect(combat.combatants[0].conditions.first?.turns == nil)
        let saved = try JSONEncoder().encode(combat)
        #expect(!String(decoding: saved, as: UTF8.self).contains("expired"))
        #expect(try JSONDecoder().decode(Combat.self, from: saved) == combat)
    }

    @Test func everyGameHasItsConditionsWithTheirRules() {
        for system in GameSystem.allCases {
            let entries = ConditionCatalog.entries(for: system)
            #expect(entries.count >= 5)
            #expect(Set(entries.map(\.name)).count == entries.count)
            #expect(entries.allSatisfy { $0.rule.hasSuffix(".") && $0.rule.count < 140 })
        }
        #expect(ConditionCatalog.rule(for: "derribado", system: .dnd)?.contains("desventaja") == true)
        #expect(ConditionCatalog.rule(for: "Herida grave", system: .cthulhu)?.contains("CON") == true)
        #expect(ConditionCatalog.rule(for: "Inventado", system: .dnd) == nil)
    }
}

struct SketchTests {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Adventure.self, PlaySession.self, Portrait.self, Sketch.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test @MainActor func sketchesAreKeptPerScene() throws {
        let container = try container()
        let adventure = SampleAdventure.make(in: container.mainContext, withSession: false)
        let data = SketchArt.example().dataRepresentation()
        adventure.setSketch(data, for: "e5", sceneTitle: "Las cuevas de la marea")
        #expect(adventure.sketch(for: "e5") == data)
        #expect(adventure.sketch(for: "e4") == nil)
        adventure.setSketch(nil, for: "e5", sceneTitle: "Las cuevas de la marea")
        #expect(adventure.sketch(for: "e5") == nil)
        #expect(adventure.sketches.isEmpty)
    }

    @Test @MainActor func sketchesFollowTheirSceneWhenTheGuideIsRedone() throws {
        let container = try container()
        let adventure = SampleAdventure.make(in: container.mainContext, withSession: false)
        adventure.setSketch(SketchArt.example().dataRepresentation(), for: "e5", sceneTitle: "Las cuevas de la marea")
        // Una guía nueva con las escenas en otro orden y otros ids.
        var redone = SampleAdventure.guide
        redone.scenes.reverse()
        for index in redone.scenes.indices { redone.scenes[index].id = "x\(index + 1)" }
        adventure.pendingGuideData = try JSONEncoder().encode(redone)
        AnalysisCenter().acceptPendingGuide(of: adventure)
        let cave = try #require(adventure.guide?.scenes.first { $0.title == "Las cuevas de la marea" })
        #expect(adventure.sketch(for: cave.id) != nil)
    }

    @Test @MainActor func exportedAdventuresCarryTheirSketches() throws {
        let container = try container()
        let adventure = SampleAdventure.make(in: container.mainContext, withSession: false)
        let data = SketchArt.example().dataRepresentation()
        adventure.setSketch(data, for: "e4", sceneTitle: "El faro de Punta Negra")
        let archive = try AdventureArchive.decode(try AdventureArchive(adventure).encoded())
        let copy = archive.restore(into: container.mainContext, existingTitles: [adventure.title])
        #expect(copy.sketch(for: "e4") == data)

        // Un archivo de una versión anterior, sin croquis, se sigue abriendo.
        var json = try JSONSerialization.jsonObject(with: try AdventureArchive(adventure).encoded()) as! [String: Any]
        json.removeValue(forKey: "sketches")
        let old = try AdventureArchive.decode(try JSONSerialization.data(withJSONObject: json))
        #expect(old.sketches == nil)
        #expect(old.restore(into: container.mainContext, existingTitles: []).sketches.isEmpty)
    }

    @Test func renderedSketchesAreUprightOnWhitePaper() throws {
        // Una raya negra arriba (y = 20 en un dibujo de 200 × 200).
        let drawing = PKDrawing(strokes: [SketchArt.stroke([CGPoint(x: 20, y: 20), CGPoint(x: 180, y: 20)], color: .black, width: 6)])
        let image = try #require(SketchArt.cgImage(drawing, area: CGRect(x: 0, y: 0, width: 200, height: 200), scale: 1,
                                                   background: CGColor(gray: 1, alpha: 1)))
        var pixels = [UInt8](repeating: 0, count: 200 * 200 * 4)
        let context = try #require(CGContext(data: &pixels, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 800,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 200))
        func darkness(row: Int) -> Int { (0..<200).filter { pixels[(row * 200 + $0) * 4] < 100 }.count }
        #expect(darkness(row: 20) > 100, "La raya está arriba")
        #expect(darkness(row: 180) == 0, "Abajo no hay nada")
        #expect(pixels[(100 * 200 + 100) * 4] == 255, "El fondo es blanco")

        let png = try #require(SketchArt.png(drawing))
        #expect(png.count > 100)
        #expect(SketchArt.thumbnail(drawing.dataRepresentation()) != nil)
        #expect(SketchArt.png(PKDrawing()) == nil)
    }
}
