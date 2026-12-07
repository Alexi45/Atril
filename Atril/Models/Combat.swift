import Foundation

struct Combatant: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var initiative: Int
    var hp: Int?
    var hpMax: Int?
    /// Personaje de la mesa al que corresponde (sus PV se sincronizan con la lista de personajes).
    var playerID: UUID?
    var conditions: [CombatCondition] = []

    var isDown: Bool { (hp ?? 1) <= 0 }
    var isPlayer: Bool { playerID != nil }
}

/// Un estado que afecta a quien combate («Aturdido», «Herida grave»), con los turnos que le quedan.
struct CombatCondition: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    /// Turnos suyos que le quedan: se descuenta al empezar cada uno y al llegar a cero se quita.
    /// `nil`: hasta que se quite a mano.
    var turns: Int?

    init(name: String, turns: Int? = nil) {
        self.name = name
        self.turns = turns
    }

    init(from decoder: Decoder) throws {
        // Las primeras versiones guardaban los estados como texto.
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self.name = name
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        turns = try container.decodeIfPresent(Int.self, forKey: .turns)
    }
}

/// Combate por turnos. Los participantes se guardan ya ordenados por iniciativa.
struct Combat: Codable, Hashable {
    var combatants: [Combatant] = []
    var round = 1
    var turn = 0
    /// Estados que se acabaron al empezar el turno actual, para avisar al máster. No se guarda.
    var expired: [String] = []

    private enum CodingKeys: String, CodingKey { case combatants, round, turn }

    var isActive: Bool { !combatants.isEmpty }
    var current: Combatant? { combatants.indices.contains(turn) ? combatants[turn] : nil }

    /// Mayor iniciativa primero; a igualdad, los personajes antes que los enemigos.
    static func ordered(_ list: [Combatant]) -> [Combatant] {
        list.sorted { a, b in
            if a.initiative != b.initiative { return a.initiative > b.initiative }
            if a.isPlayer != b.isPlayer { return a.isPlayer }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Añade y reordena sin cambiar de quién es el turno.
    mutating func add(_ new: [Combatant]) {
        let currentID = current?.id
        combatants = Self.ordered(combatants + new)
        if let currentID, let index = combatants.firstIndex(where: { $0.id == currentID }) { turn = index }
    }

    mutating func setInitiative(_ value: Int, for id: UUID) {
        guard let index = combatants.firstIndex(where: { $0.id == id }) else { return }
        let currentID = current?.id
        combatants[index].initiative = value
        combatants = Self.ordered(combatants)
        if let currentID, let index = combatants.firstIndex(where: { $0.id == currentID }) { turn = index }
    }

    mutating func remove(_ id: UUID) {
        guard let index = combatants.firstIndex(where: { $0.id == id }) else { return }
        combatants.remove(at: index)
        if index < turn { turn -= 1 }
        if turn >= combatants.count { turn = 0 }
    }

    /// Pasa al siguiente que siga en pie; al dar la vuelta empieza un asalto nuevo. Al empezar su
    /// turno, a sus estados les queda un turno menos.
    mutating func next() {
        guard !combatants.isEmpty, combatants.contains(where: { !$0.isDown }) else { return }
        repeat {
            turn += 1
            if turn >= combatants.count {
                turn = 0
                round += 1
            }
        } while combatants[turn].isDown
        expired = []
        var kept: [CombatCondition] = []
        for var condition in combatants[turn].conditions {
            if let turns = condition.turns {
                guard turns > 1 else {
                    expired.append(condition.name)
                    continue
                }
                condition.turns = turns - 1
            }
            kept.append(condition)
        }
        combatants[turn].conditions = kept
    }

    mutating func previous() {
        expired = []
        guard !combatants.isEmpty, combatants.contains(where: { !$0.isDown }) else { return }
        repeat {
            turn -= 1
            if turn < 0 {
                turn = combatants.count - 1
                round = max(1, round - 1)
            }
        } while combatants[turn].isDown
    }

    mutating func addCondition(_ condition: CombatCondition, to id: UUID) {
        guard let index = combatants.firstIndex(where: { $0.id == id }) else { return }
        // El mismo estado otra vez solo renueva su duración.
        combatants[index].conditions.removeAll { $0.name == condition.name }
        combatants[index].conditions.append(condition)
    }

    mutating func removeCondition(_ conditionID: UUID, from id: UUID) {
        guard let index = combatants.firstIndex(where: { $0.id == id }) else { return }
        combatants[index].conditions.removeAll { $0.id == conditionID }
    }

    mutating func changeHP(_ id: UUID, by amount: Int) {
        guard let index = combatants.firstIndex(where: { $0.id == id }), let hp = combatants[index].hp else { return }
        combatants[index].hp = hp + amount
    }
}

/// Lee lo útil para el combate de unas estadísticas en texto («PV 13», «DES 50», «CA 15»).
struct StatBlock: Hashable {
    var hp: Int?
    var dexterity: Int?
    var initiativeBonus: Int?
    var armorClass: Int?

    init(hp: Int? = nil, dexterity: Int? = nil, initiativeBonus: Int? = nil, armorClass: Int? = nil) {
        self.hp = hp
        self.dexterity = dexterity
        self.initiativeBonus = initiativeBonus
        self.armorClass = armorClass
    }

    init(parsing original: String) {
        // Los manuales suelen escribir el menos tipográfico: «DES 8 (−1)».
        let text = original.replacingOccurrences(of: "−", with: "-")
        let range = NSRange(text.startIndex..., in: text)
        func number(_ pattern: NSRegularExpression) -> Int? {
            guard let match = pattern.firstMatch(in: text, range: range), let found = Range(match.range, in: text) else { return nil }
            let digits = text[found].split(whereSeparator: { !$0.isNumber && $0 != "-" && $0 != "+" }).last.map(String.init)
            return digits.flatMap { Int($0.replacingOccurrences(of: "+", with: "")) }
        }
        hp = number(Self.hitPoints)
        dexterity = number(Self.dexterityValue)
        initiativeBonus = number(Self.initiativeValue) ?? number(Self.dexterityModifier)
        armorClass = number(Self.armorValue)
    }

    /// Las expresiones se compilan una vez: el guion entero se revisa línea a línea.
    private static func pattern(_ value: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: value, options: .caseInsensitive)
    }

    private static let hitPoints = pattern(#"\b(PV|PG|HP|puntos de (vida|golpe))\s*:?\s*\d+"#)
    private static let dexterityValue = pattern(#"\b(DES|DEX|destreza)\s*:?\s*\d+"#)
    private static let initiativeValue = pattern(#"\b(iniciativa|init)\s*:?\s*[+-]?\d+"#)
    private static let dexterityModifier = pattern(#"\b(DES|DEX)\s*\d+\s*\(\s*[+-]\d+\s*\)"#)
    private static let armorValue = pattern(#"\b(CA|AC|clase de armadura)\s*:?\s*\d+"#)

    /// Si la línea trae puntos de vida: sin ellos no hay estadísticas que leer.
    static func mentionsHitPoints(_ text: String) -> Bool {
        hitPoints.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Iniciativa de un enemigo: en Cthulhu manda la DES; en D&D, d20 + modificador.
    func initiative(system: GameSystem, roll: (Int) -> Int = { Int.random(in: 1...$0) }) -> Int {
        switch system {
        case .cthulhu:
            return dexterity ?? 50
        case .dnd, .other:
            let bonus = initiativeBonus ?? dexterity.map { $0 > 30 ? 0 : ($0 - 10) / 2 } ?? 0
            return roll(20) + bonus
        }
    }
}

/// Estados habituales de cada juego, con lo que suponen en una frase para tenerlo delante en el
/// turno de quien los sufre.
enum ConditionCatalog {
    struct Entry: Identifiable, Hashable {
        let name: String
        let rule: String
        var id: String { name }
    }

    /// Duraciones que se ofrecen, en turnos de quien lo sufre (`nil`: hasta que se quite).
    static let durations: [(label: String, turns: Int?)] = [
        ("Hasta su próximo turno", 1), ("2 turnos", 2), ("3 turnos", 3), ("1 minuto (10 turnos)", 10), ("Hasta que se quite", nil),
    ]

    static func entries(for system: GameSystem) -> [Entry] {
        switch system {
        case .dnd: dnd
        case .cthulhu: cthulhu
        case .other: other
        }
    }

    static func rule(for name: String, system: GameSystem) -> String? {
        entries(for: system).first { Prose.fold($0.name) == Prose.fold(name) }?.rule
    }

    private static let dnd: [Entry] = [
        Entry(name: "Agarrado", rule: "Su velocidad es 0. Se suelta si quien lo agarra queda incapacitado o se aleja."),
        Entry(name: "Apresado", rule: "Velocidad 0; desventaja en sus ataques y en salvaciones de Destreza; los ataques contra él tienen ventaja."),
        Entry(name: "Asustado", rule: "Desventaja en pruebas y ataques mientras vea la fuente de su miedo, y no puede acercarse a ella."),
        Entry(name: "Aturdido", rule: "Incapacitado y sin moverse; falla las salvaciones de Fuerza y Destreza; los ataques contra él tienen ventaja."),
        Entry(name: "Cegado", rule: "Falla lo que requiera ver; desventaja en sus ataques; los ataques contra él tienen ventaja."),
        Entry(name: "Concentrado", rule: "Si recibe daño, salvación de Constitución (CD 10 o la mitad del daño, lo que sea mayor) o pierde el conjuro."),
        Entry(name: "Derribado", rule: "Solo se arrastra; desventaja en sus ataques; cuerpo a cuerpo contra él con ventaja, a distancia con desventaja."),
        Entry(name: "Ensordecido", rule: "Falla lo que requiera oír."),
        Entry(name: "Envenenado", rule: "Desventaja en tiradas de ataque y en pruebas de característica."),
        Entry(name: "Hechizado", rule: "No puede atacar a quien lo hechizó, que tiene ventaja al tratar con él."),
        Entry(name: "Incapacitado", rule: "No puede hacer acciones ni reacciones."),
        Entry(name: "Inconsciente", rule: "Incapacitado y derribado; falla salvaciones de Fuerza y Destreza; los golpes a 1,5 m contra él son críticos."),
        Entry(name: "Invisible", rule: "Ventaja en sus ataques; desventaja en los ataques contra él."),
        Entry(name: "Paralizado", rule: "Incapacitado, no se mueve ni habla; falla salvaciones de Fuerza y Destreza; los golpes a 1,5 m son críticos."),
        Entry(name: "Petrificado", rule: "Convertido en piedra: incapacitado y con resistencia a todo el daño."),
    ]

    private static let cthulhu: [Entry] = [
        Entry(name: "Herida grave", rule: "Tirada de CON o cae inconsciente. Si llega a 0 PV con una herida grave, está moribundo."),
        Entry(name: "Moribundo", rule: "Tirada de CON al final de cada asalto o muere; Primeros auxilios lo estabiliza durante un rato."),
        Entry(name: "Inconsciente", rule: "No actúa hasta recuperarse o recibir Primeros auxilios o Medicina."),
        Entry(name: "Locura temporal", rule: "Ataque de locura: durante 1D10 asaltos el guardián decide lo que hace."),
        Entry(name: "Aturdido", rule: "Pierde su siguiente acción."),
        Entry(name: "Agarrado", rule: "Para soltarse necesita ganar una tirada enfrentada de FUE o DES."),
        Entry(name: "A cubierto", rule: "Los disparos contra él sufren un dado de penalización."),
    ]

    private static let other: [Entry] = [
        Entry(name: "Aturdido", rule: "Pierde su siguiente acción."),
        Entry(name: "Derribado", rule: "Está en el suelo: levantarse le cuesta moverse."),
        Entry(name: "Envenenado", rule: "Sufre una penalización en lo que intente."),
        Entry(name: "Asustado", rule: "No se acerca a lo que le asusta."),
        Entry(name: "Inconsciente", rule: "No actúa hasta que lo despierten o lo curen."),
    ]
}
