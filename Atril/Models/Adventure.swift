import CryptoKit
import Foundation
import SwiftData

@Model
final class Adventure {
    var id = UUID()
    var title = ""
    var systemRaw = GameSystem.cthulhu.rawValue
    var script = ""
    var sourceFileName: String?
    var createdAt = Date()
    var updatedAt = Date()
    var guideData: Data?
    /// Huella del guion con el que se generó la guía, para avisar si el guion cambia.
    var analyzedScriptHash: String?
    /// Motor que preparó la guía: «basic», «onDevice», «cloud» o «claude».
    var guideEngine: String?
    /// Cuándo se editó la guía a mano: la IA no la sustituye sin preguntar.
    var guideEditedAt: Date?
    /// Guía que terminó la IA mientras el máster la estaba editando, a la espera de que decida.
    var pendingGuideData: Data?
    var pendingGuideEngine: String?
    /// Elementos de la lista «Antes de jugar» ya hechos.
    var prepDone: [String] = []
    /// Duración prevista de cada sesión, para el plan y los avisos de ritmo.
    var sessionHours: Double = 3
    @Relationship(deleteRule: .cascade, inverse: \PlaySession.adventure)
    var sessions: [PlaySession] = []
    @Relationship(deleteRule: .cascade, inverse: \Portrait.adventure)
    var portraits: [Portrait] = []
    @Relationship(deleteRule: .cascade, inverse: \Sketch.adventure)
    var sketches: [Sketch] = []

    init(title: String, system: GameSystem, script: String, sourceFileName: String? = nil) {
        self.title = title
        self.systemRaw = system.rawValue
        self.script = script
        self.sourceFileName = sourceFileName
    }

    var system: GameSystem {
        get { GameSystem(rawValue: systemRaw) ?? .other }
        set { systemRaw = newValue.rawValue }
    }

    var guide: AdventureGuide? {
        get { guideData.flatMap(AdventureGuide.decode) }
        set {
            guideData = newValue?.encoded()
            analyzedScriptHash = newValue == nil ? nil : scriptHash
            updatedAt = .now
        }
    }

    var isGuideStale: Bool { guideData != nil && analyzedScriptHash != scriptHash }

    /// Huella del guion actual. Esto y lo siguiente se calcula una vez por versión del guion:
    /// las vistas lo piden en cada repintado.
    var scriptHash: String { ScriptFacts.hash.value(for: self, script: script) }
    var wordCount: Int { ScriptFacts.words.value(for: self, script: script) }
    /// El guion en párrafos, para mostrarlo.
    var scriptParagraphs: [String] { ScriptFacts.paragraphs.value(for: self, script: script) }

    /// La guía la hicieron las heurísticas, no una IA.
    var isBasicGuide: Bool { guideData != nil && (guideEngine ?? "basic") == "basic" }

    var guideEngineLabel: String {
        switch guideEngine {
        case "cloud": "IA de Apple (nube privada)"
        case "onDevice": "IA de Apple (en el dispositivo)"
        case "claude": "Claude"
        case "sample": "guía de ejemplo"
        default: "organización automática básica"
        }
    }

    var sortedSessions: [PlaySession] { sessions.sorted { $0.lastPlayedAt > $1.lastPlayedAt } }

    /// Retrato de un PNJ, buscado por nombre (con o sin tratamiento).
    func portrait(for name: String) -> Data? {
        portraits.first { Prose.sameName($0.npcName, name) }?.imageData
    }

    /// Al cambiar el nombre de un PNJ, su retrato le sigue.
    func renamePortrait(from old: String, to new: String) {
        portraits.first { Prose.sameName($0.npcName, old) }?.npcName = new
    }

    func setPortrait(_ data: Data?, for name: String) {
        if let existing = portraits.first(where: { Prose.sameName($0.npcName, name) }) {
            if let data {
                existing.imageData = data
            } else {
                portraits.removeAll { $0 === existing }
                modelContext?.delete(existing)
            }
        } else if let data {
            let portrait = Portrait(npcName: name, imageData: data)
            modelContext?.insert(portrait)
            portraits.append(portrait)
        }
        updatedAt = .now
    }

    /// Croquis dibujado para una escena (datos de PencilKit).
    func sketch(for sceneID: String) -> Data? {
        sketches.first { $0.sceneID == sceneID }?.drawingData
    }

    /// Guarda el croquis de una escena; sin datos (o un dibujo vacío), lo quita.
    func setSketch(_ data: Data?, for sceneID: String, sceneTitle: String) {
        if let existing = sketches.first(where: { $0.sceneID == sceneID }) {
            if let data {
                existing.drawingData = data
                existing.sceneTitle = sceneTitle
                existing.updatedAt = .now
            } else {
                sketches.removeAll { $0 === existing }
                modelContext?.delete(existing)
            }
        } else if let data {
            let sketch = Sketch(sceneID: sceneID, sceneTitle: sceneTitle, drawingData: data)
            modelContext?.insert(sketch)
            sketches.append(sketch)
        }
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

private enum ScriptFacts {
    static let hash = ScriptDerived { Adventure.hash($0) }
    static let words = ScriptDerived { WordCounter.count($0) }
    static let paragraphs = ScriptDerived { $0.components(separatedBy: "\n\n") }
}

/// Retrato de un PNJ. Va por nombre y no por id: así sobrevive a un nuevo análisis del guion.
@Model
final class Portrait {
    var npcName = ""
    @Attribute(.externalStorage) var imageData = Data()
    var adventure: Adventure?

    init(npcName: String, imageData: Data) {
        self.npcName = npcName
        self.imageData = imageData
    }
}

/// Croquis a mano de una escena (un mapa de la cripta, la planta de la casa), hecho en mesa.
/// Es de la aventura, no de la sesión: el sitio sigue igual de una sesión a otra.
@Model
final class Sketch {
    var sceneID = ""
    /// Título de la escena, para volver a encontrarla si se rehace la guía y cambian los ids.
    var sceneTitle = ""
    @Attribute(.externalStorage) var drawingData = Data()
    var updatedAt = Date()
    var adventure: Adventure?

    init(sceneID: String, sceneTitle: String, drawingData: Data) {
        self.sceneID = sceneID
        self.sceneTitle = sceneTitle
        self.drawingData = drawingData
    }
}

@Model
final class PlaySession {
    var id = UUID()
    var number = 1
    var startedAt = Date()
    var lastPlayedAt = Date()
    var elapsed: TimeInterval = 0
    var currentSceneID: String?
    var visitedSceneIDs: [String] = []
    var foundClueIDs: [String] = []
    var notesData = Data()
    var playersData = Data()
    var chatData = Data()
    /// Resumen para los jugadores que se preparó al cerrar esta sesión.
    var playerSummary: String?
    /// «Previamente…»: resumen de la sesión anterior para leer al empezar esta.
    var recap: String?
    var recapDismissed = false
    /// Combate en curso, si lo hay.
    var combatData = Data()
    var adventure: Adventure?

    init(number: Int, adventure: Adventure) {
        self.number = number
        self.adventure = adventure
        self.currentSceneID = adventure.guide?.scenes.first?.id
    }

    var title: String { "Sesión \(number)" }

    var notes: [SessionNote] {
        get { Self.decode(notesData) }
        set { notesData = Self.encode(newValue) }
    }

    var players: [Player] {
        get { Self.decode(playersData) }
        set { playersData = Self.encode(newValue) }
    }

    var chat: [TutorMessage] {
        get { Self.decode(chatData) }
        set { chatData = Self.encode(newValue) }
    }

    private static func decode<T: Decodable>(_ data: Data) -> [T] {
        guard !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([T].self, from: data)) ?? []
    }

    private static func encode<T: Encodable>(_ value: [T]) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }
}
