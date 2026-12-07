import Foundation
import Testing
@testable import Atril

struct ClueWebTests {
    @Test func findsWhereTheSampleCluesLead() throws {
        let web = ClueWeb(SampleAdventure.guide)
        #expect(web.isInformative)
        #expect(try #require(web.report("e5")).leads.map(\.id).sorted() == ["p4", "p5"])
        #expect(try #require(web.report("e4")).leads.map(\.id).contains("p2"))
        #expect(web.report("e4")?.strength == .solid)
        #expect(web.report("e3")?.strength == .fair)
        #expect(web.weak.map(\.scene.id) == ["e2", "e6"])
        #expect(web.singleSourceCore.map(\.clue.id) == ["p3", "p4", "p6"])
        // La primera escena es donde empiezan: no se evalúa.
        #expect(web.report("e1") == nil)
    }

    @Test func basicGuidesSayWhereAClueLeadsWhenTheScriptDoes() throws {
        let guide = HeuristicAnalyzer.analyze(script: SampleAdventure.script, system: .cthulhu)
        let clue = try #require(guide.clues.first { $0.detail.contains("lleva a hablar con Xuacu") })
        #expect(clue.leadsTo == "hablar con Xuacu en la taberna")
        let web = ClueWeb(guide)
        let tavern = try #require(guide.scenes.first { $0.title.contains("taberna") })
        #expect(web.report(tavern.id)?.leads.map(\.id) == [clue.id])
        // Sin conexiones y con pocas pistas con destino, no se da la investigación por rota.
        #expect(!web.isInformative)
    }

    @Test func suggestionsStrengthenAWeakScene() throws {
        var guide = SampleAdventure.guide
        let before = try #require(ClueWeb(guide).report("e2"))
        let suggestions = ClueWeb(guide).suggestions(for: before, in: guide)
        #expect(suggestions.count == 2)
        #expect(suggestions.allSatisfy { $0.sceneID == "e1" && $0.leadsTo == "La taberna de la Remedios" })
        for suggestion in suggestions { guide.add(suggestion) }
        let after = try #require(ClueWeb(guide).report("e2"))
        #expect(after.strength > before.strength)
        #expect(guide.scene("e1")?.clueIDs.count == 3)
    }

    @Test func onlyNPCsWhoMoveAroundGoLookingForThePlayers() throws {
        var guide = SampleAdventure.guide
        // Nada lleva ya a la pleamar ni a la parroquia.
        for index in guide.scenes.indices { guide.scenes[index].exits.removeAll { $0.sceneID == "e6" || $0.sceneID == "e3" } }
        let web = ClueWeb(guide)
        let finale = try #require(web.report("e6"))
        #expect(finale.strength == .none)
        #expect(web.suggestions(for: finale, in: guide).contains { $0.title == "Marina Rivas va a buscarlos" })
        // Don Ramiro solo sale en la parroquia: no va a buscar a nadie.
        let church = try #require(web.report("e3"))
        #expect(!web.suggestions(for: church, in: guide).contains { $0.title.contains("va a buscarlos") })
    }

    @Test func offeringACoreClueElsewhereClearsTheWarning() {
        var guide = SampleAdventure.guide
        let web = ClueWeb(guide)
        let report = web.singleSourceCore.first { $0.clue.id == "p3" }!
        let other = web.otherSources(for: report, in: guide)
        #expect(!other.isEmpty && !other.contains { $0.id == "e3" })
        guide.offer("p3", inScene: other[0].id)
        #expect(!ClueWeb(guide).singleSourceCore.contains { $0.clue.id == "p3" })
        #expect(guide.clues(in: guide.scene(other[0].id)!).contains { $0.id == "p3" })
    }

    @Test func readsWhereAClueIdeaIsFound() {
        let matcher = ClueWeb.Matcher(SampleAdventure.guide)
        #expect(ClueWeb.Matcher.locationPart(of: "En la casa del farero encuentran un diario. Esto los lleva a la taberna.")
            == "En la casa del farero encuentran un diario. Esto los ")
        #expect(matcher.scene(mentionedIn: "En la gruta bajo el faro encuentran la piedra")?.scene.id == "e5")
        #expect(matcher.scene(mentionedIn: "En la taberna, Xuacu cuenta que vio una luz")?.scene.id == "e2")
        #expect(matcher.scene(mentionedIn: "Un pescador encuentra una botella") == nil)
    }

    @Test func noticesWhenNothingLeadsToTheNextScene() throws {
        var guide = SampleAdventure.guide
        guide.scenes[2].exits = []
        let web = ClueWeb(guide)
        let stranded = try #require(web.stranded(after: "e3", in: guide, visited: ["e1", "e2", "e3"], found: []))
        #expect(stranded.scene.id == "e4")
        #expect(stranded.missed.map(\.id).contains("p2"))
        // Con una de las pistas, o con la taberna aún por jugar, hay camino.
        #expect(web.stranded(after: "e3", in: guide, visited: ["e1", "e2", "e3"], found: ["p2"]) == nil)
        #expect(web.stranded(after: "e3", in: guide, visited: ["e1", "e3"], found: []) == nil)
        // Con la salida de la parroquia al faro, también.
        #expect(ClueWeb(SampleAdventure.guide).stranded(after: "e3", in: SampleAdventure.guide, visited: ["e1", "e2", "e3"], found: []) == nil)

        let hints = Coach.hints(Coach.State(
            system: .cthulhu, guide: guide, sceneID: "e3", timeInScene: 600, sessionElapsed: 3600, sessionHours: 3,
            players: [], sanityAtSceneStart: [:], minutesSinceLastNote: 5, leftBehind: [], stranded: stranded
        ))
        #expect(hints.first?.title == "Nada les lleva ya a «El faro de Punta Negra»")
    }
}
