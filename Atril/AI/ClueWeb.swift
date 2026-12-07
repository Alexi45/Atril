import Foundation

/// La «regla de las tres pistas» (Justin Alexander): a cada sitio al que tengan que llegar los
/// jugadores deberían llevarles varias pistas, porque se saltarán alguna, no entenderán otra o
/// fallarán la tirada. Atril mira qué pistas y qué conexiones llevan a cada escena, avisa de
/// dónde puede atascarse la partida y propone pistas de refuerzo.
struct ClueWeb {
    enum Strength: Int, Comparable {
        case none, fragile, fair, solid

        init(ways: Int) {
            self = ways >= 3 ? .solid : ways == 2 ? .fair : ways == 1 ? .fragile : .none
        }

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        var label: String {
            switch self {
            case .none: "Sin caminos"
            case .fragile: "Frágil"
            case .fair: "Aceptable"
            case .solid: "Sólida"
            }
        }
    }

    /// Un camino hasta una escena: una pista que se consigue en otra, o una salida de otra
    /// escena con condición propia («Preguntan por don Ramiro»).
    struct Way: Hashable {
        enum Kind: Hashable {
            case clue(AdventureGuide.Clue)
            case exit(String)
        }

        let kind: Kind
        let from: AdventureGuide.Scene

        var clue: AdventureGuide.Clue? {
            if case .clue(let clue) = kind { return clue }
            return nil
        }
    }

    struct SceneReport: Identifiable {
        let scene: AdventureGuide.Scene
        /// Posición en el guion, desde 1.
        let number: Int
        let ways: [Way]

        var id: String { scene.id }
        var strength: Strength { Strength(ways: ways.count) }
        var leads: [AdventureGuide.Clue] { ways.compactMap(\.clue) }
    }

    /// Una pista clave que solo se puede conseguir en una escena: si se la saltan, se pierde.
    struct CoreReport: Identifiable {
        let clue: AdventureGuide.Clue
        let source: AdventureGuide.Scene

        var id: String { clue.id }
    }

    /// Una pista nueva propuesta para reforzar el camino a una escena.
    struct Suggestion: Hashable, Identifiable {
        var title: String
        var detail: String
        /// Escena donde se encontraría.
        var sceneID: String
        var leadsTo: String

        var id: String { "\(sceneID)|\(title)" }
    }

    /// Todas las escenas menos la primera, que es donde empiezan.
    let reports: [SceneReport]
    let singleSourceCore: [CoreReport]
    /// Cuántas pistas dicen (o dejan ver) a qué escena llevan, para avisar si casi ninguna lo dice.
    let cluesWithTarget: Int
    let clueCount: Int
    /// Conexiones entre escenas con condición propia (no solo «cuando terminen»).
    let explicitExits: Int
    private let sources: [String: [AdventureGuide.Scene]]

    /// Si la guía dice lo bastante de cómo se pasa de una escena a otra para que el análisis
    /// signifique algo: una guía sin conexiones y con pocas pistas con destino lo daría todo por roto.
    var isInformative: Bool { explicitExits > 0 || (clueCount >= 3 && cluesWithTarget * 4 >= clueCount * 3) }

    /// Escenas a las que lleva un camino o ninguno.
    var weak: [SceneReport] { reports.filter { $0.strength <= .fragile } }

    var overall: Strength { reports.map(\.strength).min() ?? .solid }

    func report(_ sceneID: String) -> SceneReport? { reports.first { $0.scene.id == sceneID } }

    /// Escenas donde se puede conseguir una pista.
    func sources(of clue: AdventureGuide.Clue) -> [AdventureGuide.Scene] { sources[clue.id] ?? [] }

    init(_ guide: AdventureGuide) {
        let scenes = guide.scenes
        var sources: [String: [AdventureGuide.Scene]] = [:]
        for clue in guide.clues {
            sources[clue.id] = scenes.filter { $0.id == clue.sceneID || $0.clueIDs.contains(clue.id) }
        }
        self.sources = sources

        let matcher = Matcher(guide)
        var leads: [String: [Way]] = [:]
        var targeted = 0
        for clue in guide.clues {
            let from = sources[clue.id] ?? []
            guard let target = matcher.target(of: clue, excluding: Set(from.map(\.id))) else { continue }
            targeted += 1
            // La pista cuenta una vez, desde la primera escena donde se consigue.
            if let origin = from.first { leads[target.id, default: []].append(Way(kind: .clue(clue), from: origin)) }
        }

        reports = scenes.enumerated().dropFirst().map { index, scene in
            var ways = leads[scene.id] ?? []
            let withClue = Set(ways.map(\.from.id))
            for other in scenes where other.id != scene.id && !withClue.contains(other.id) {
                if let exit = other.exits.first(where: { $0.sceneID == scene.id && !Self.isSequential($0.condition) }) {
                    ways.append(Way(kind: .exit(exit.condition), from: other))
                }
            }
            return SceneReport(scene: scene, number: index + 1, ways: ways)
        }
        singleSourceCore = guide.clues.filter(\.isCore).compactMap { clue in
            let from = sources[clue.id] ?? []
            return from.count == 1 ? CoreReport(clue: clue, source: from[0]) : nil
        }
        cluesWithTarget = targeted
        clueCount = guide.clues.count
        explicitExits = scenes.flatMap(\.exits).filter { !Self.isSequential($0.condition) }.count
    }

    /// La salida que pone el propio Atril para seguir el orden del guion no es un camino.
    static func isSequential(_ condition: String) -> Bool {
        let folded = Prose.fold(condition)
        return folded.isEmpty || folded == "cuando terminen esta escena"
    }

    // MARK: - A qué escena lleva una pista

    /// Compara «a dónde lleva» la pista (o, si no lo dice, lo que revela) con el título, el lugar
    /// y los PNJ de cada escena. Lo que sale en muchas escenas («faro» en una aventura del faro)
    /// pesa menos que lo que solo sale en una.
    struct Matcher {
        let guide: AdventureGuide
        private let keywords: [[String: Double]]
        private let frequency: [String: Int]

        init(_ guide: AdventureGuide) {
            self.guide = guide
            keywords = guide.scenes.map { scene in
                var weights: [String: Double] = [:]
                func add(_ text: String, _ weight: Double) {
                    for term in ScriptIndex.terms(text) where !Prose.honorifics.contains(term) {
                        weights[term] = max(weights[term] ?? 0, weight)
                    }
                }
                add(scene.title, 3)
                add(scene.place, 2)
                for npc in scene.npcIDs.compactMap(guide.npc) { add(npc.name, 2) }
                return weights
            }
            var frequency: [String: Int] = [:]
            for weights in keywords { for term in weights.keys { frequency[term, default: 0] += 1 } }
            self.frequency = frequency
        }

        func target(of clue: AdventureGuide.Clue, excluding own: Set<String>) -> AdventureGuide.Scene? {
            let origin = guide.scenes.firstIndex { own.contains($0.id) } ?? 0
            if let scene = best(for: clue.leadsTo, weight: 2, threshold: 2, origin: origin, excluding: own) { return scene }
            return best(for: Self.leadPart(of: clue.detail), weight: 1, threshold: 3, origin: origin, excluding: own)
        }

        private func best(for text: String, weight: Double, threshold: Double, origin: Int, excluding own: Set<String>) -> AdventureGuide.Scene? {
            let terms = ScriptIndex.terms(text).uniqued
            guard !terms.isEmpty else { return nil }
            var best: (index: Int, score: Double, distance: Int)?
            for (index, scene) in guide.scenes.enumerated() where !own.contains(scene.id) {
                let score = terms.reduce(0.0) { total, term in
                    guard let value = keywords[index][term], let count = frequency[term] else { return total }
                    return total + weight * value / Double(count)
                }
                guard score >= threshold else { continue }
                // A igualdad, la escena más cercana hacia delante: las pistas suelen llevar adelante.
                let distance = (index - origin + guide.scenes.count) % guide.scenes.count
                if best == nil || score > best!.score || (score == best!.score && distance < best!.distance) {
                    best = (index, score, distance)
                }
            }
            return best.map { guide.scenes[$0.index] }
        }

        /// La escena que más claramente nombra un texto (por título, lugar o PNJ), si alguna destaca.
        func scene(mentionedIn text: String, threshold: Double = 3) -> (index: Int, scene: AdventureGuide.Scene)? {
            let terms = ScriptIndex.terms(text).uniqued
            var best: (index: Int, score: Double)?
            for index in guide.scenes.indices {
                let score = terms.reduce(0.0) { total, term in
                    guard let value = keywords[index][term], let count = frequency[term] else { return total }
                    return total + value / Double(count)
                }
                if score >= threshold, score > (best?.score ?? 0) { best = (index, score) }
            }
            return best.map { ($0.index, guide.scenes[$0.index]) }
        }

        /// Lo que dice dónde se encuentra una pista: lo anterior a «lleva a», «dirige»… (lo de
        /// después es a dónde lleva).
        static func locationPart(of text: String) -> String {
            let lowered = text.lowercased()
            let cut = ["lleva", "dirige", "conduce", "señala", "apunta", "indica"]
                .compactMap { lowered.range(of: $0)?.lowerBound }
                .min()
            return cut.map { String(text.prefix(lowered.distance(from: lowered.startIndex, to: $0))) } ?? text
        }

        /// Si lo que revela la pista dice a dónde lleva («… lleva a hablar con Xuacu en la
        /// taberna»), solo esa parte; si no, todo.
        static func leadPart(of detail: String) -> String {
            explicitLead(in: detail) ?? detail
        }

        /// Lo que sigue a «lleva a», «conduce a», «señala»… en el texto de una pista, sin el
        /// paréntesis ni el punto finales: «hablar con Xuacu en la taberna».
        static func explicitLead(in text: String) -> String? {
            let cues = ["lleva a", "llevan a", "conduce a", "conducen a", "apunta a", "señala", "indica", "hacia"]
            let lowered = text.lowercased()
            for cue in cues {
                guard let range = lowered.range(of: cue) else { continue }
                let offset = lowered.distance(from: lowered.startIndex, to: range.upperBound)
                let lead = String(text.dropFirst(offset)).trimmingCharacters(in: CharacterSet(charactersIn: " .;:)»\"").union(.whitespacesAndNewlines))
                return lead.isEmpty ? nil : lead
            }
            return nil
        }
    }

    // MARK: - En mesa

    /// La siguiente escena del guion, cuando ya nada les lleva a ella.
    struct Stranded {
        var scene: AdventureGuide.Scene
        /// Las pistas que llevaban allí y que se quedaron en escenas que ya han pasado.
        var missed: [AdventureGuide.Clue]
    }

    /// Si las pistas que llevan a la siguiente escena estaban en escenas ya jugadas y no las
    /// encontraron (ni queda ninguna aquí o más adelante, ni una salida de esta escena lleva allí).
    func stranded(after sceneID: String?, in guide: AdventureGuide, visited: Set<String>, found: Set<String>) -> Stranded? {
        guard let index = guide.scenes.firstIndex(where: { $0.id == sceneID }), index + 1 < guide.scenes.count else { return nil }
        let next = guide.scenes[index + 1]
        guard !visited.contains(next.id), let report = report(next.id) else { return nil }
        let leads = report.leads
        guard !leads.isEmpty, leads.allSatisfy({ !found.contains($0.id) }) else { return nil }
        let stillThere = leads.contains { clue in sources(of: clue).contains { $0.id == sceneID || !visited.contains($0.id) } }
        let exit = guide.scenes[index].exits.contains { $0.sceneID == next.id && !Self.isSequential($0.condition) }
        return stillThere || exit ? nil : Stranded(scene: next, missed: leads)
    }

    // MARK: - Propuestas

    /// Pistas de refuerzo para llegar a una escena, en escenas anteriores: un PNJ que habla de
    /// ella, algo escrito que la señala y, si hace falta, que alguien de esa escena vaya a buscarlos.
    func suggestions(for report: SceneReport, in guide: AdventureGuide) -> [Suggestion] {
        let index = report.number - 1
        guard index > 0 else { return [] }
        let scene = report.scene
        let destination = "«\(scene.place.isEmpty ? scene.title : scene.place)»"
        let alreadyLeading = Set(report.ways.map(\.from.id))
        // Las escenas anteriores, de la más cercana a la más lejana; primero las que aún no llevan aquí.
        let earlier = guide.scenes[..<index].reversed()
        let pool = earlier.filter { !alreadyLeading.contains($0.id) } + earlier.filter { alreadyLeading.contains($0.id) }

        var result: [Suggestion] = []
        let present = Set(scene.npcIDs)
        if let host = pool.first(where: { !$0.npcIDs.filter { !present.contains($0) }.isEmpty }),
           let npc = host.npcIDs.filter({ !present.contains($0) }).compactMap(guide.npc).first {
            result.append(Suggestion(
                title: "\(npc.name) habla de «\(scene.title)»",
                detail: "Si le preguntan, \(npc.name) les cuenta algo que les lleva a \(destination).",
                sceneID: host.id, leadsTo: scene.title
            ))
        }
        if let place = pool.first(where: { candidate in !result.contains { $0.sceneID == candidate.id } }) ?? pool.first {
            result.append(Suggestion(
                title: "Algo escrito que señala «\(scene.title)»",
                detail: "En «\(place.title)» encuentran una nota, un recorte o un mapa que señala \(destination).",
                sceneID: place.id, leadsTo: scene.title
            ))
        }
        // Solo un PNJ que se mueve por la aventura (sale en más de una escena) puede ir a buscarlos.
        let mobile = scene.npcIDs.filter { id in guide.scenes.filter { $0.npcIDs.contains(id) }.count > 1 }
        if report.strength == .none, let previous = earlier.first, let npc = mobile.compactMap(guide.npc).first {
            result.append(Suggestion(
                title: "\(npc.name) va a buscarlos",
                detail: "Si no dan con el camino, \(npc.name) aparece en «\(previous.title)» y les lleva a \(destination).",
                sceneID: previous.id, leadsTo: scene.title
            ))
        }
        return result
    }

    /// Otras escenas donde poner también una pista clave: las más cercanas a la suya, primero las
    /// que tienen PNJ (alguien que pueda contarla).
    func otherSources(for report: CoreReport, in guide: AdventureGuide, limit: Int = 2) -> [AdventureGuide.Scene] {
        guard let origin = guide.scenes.firstIndex(where: { $0.id == report.source.id }) else { return [] }
        return guide.scenes.enumerated()
            .filter { $0.element.id != report.source.id }
            .sorted { a, b in
                let first = (a.element.npcIDs.isEmpty ? 1 : 0, abs(a.offset - origin), a.offset < origin ? 1 : 0)
                let second = (b.element.npcIDs.isEmpty ? 1 : 0, abs(b.offset - origin), b.offset < origin ? 1 : 0)
                return first < second
            }
            .prefix(limit)
            .map(\.element)
    }
}

extension AdventureGuide {
    /// Añade una pista de refuerzo en la escena que propone.
    mutating func add(_ suggestion: ClueWeb.Suggestion) {
        guard let index = scenes.firstIndex(where: { $0.id == suggestion.sceneID }) else { return }
        let clue = Clue(id: nextClueID(), title: suggestion.title, detail: suggestion.detail,
                        sceneID: suggestion.sceneID, leadsTo: suggestion.leadsTo, isCore: false)
        clues.append(clue)
        scenes[index].clueIDs.append(clue.id)
    }

    /// Hace que una pista también se pueda conseguir en otra escena.
    mutating func offer(_ clueID: String, inScene sceneID: String) {
        guard let index = scenes.firstIndex(where: { $0.id == sceneID }), !scenes[index].clueIDs.contains(clueID) else { return }
        scenes[index].clueIDs.append(clueID)
    }
}
