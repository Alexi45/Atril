import SwiftUI

/// Solidez de la investigación (regla de las tres pistas): a qué escenas lleva un solo camino o
/// ninguno, qué pistas clave están en un único sitio y cómo reforzarlo con un toque.
struct InvestigationView: View {
    @Bindable var adventure: Adventure
    let guide: AdventureGuide
    @State private var ideas: [String: [ClueWeb.Suggestion]] = [:]
    @State private var loadingIdeas: String?
    @State private var ideasError: String?

    private var tint: Color { adventure.system.accent }

    var body: some View {
        let web = ClueWeb(guide)
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel(title: "Solidez de la investigación", symbol: "point.3.filled.connected.trianglepath.dotted")
            Text(verdict(web)).font(.headline)
            Text("Los jugadores se saltan pistas, no entienden otras o fallan la tirada: a cada escena deberían llevarles varios caminos.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if web.isInformative {
                if web.clueCount > 0, web.cluesWithTarget * 2 < web.clueCount {
                    Label("Pocas pistas dicen a dónde llevan. Complétalo en «Lleva a…» al editar cada escena y el análisis será más fino.",
                          systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(web.weak) { report in
                    weakScene(report, web: web)
                }
            } else {
                Label("Esta guía aún no dice a dónde lleva cada pista ni cómo se pasa de una escena a otra. Complétalo al editar las escenas («Lleva a…» en las pistas y «Desde aquí» en las salidas) o prepara la guía con la IA, y Atril te dirá dónde puede atascarse la partida.",
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(web.singleSourceCore) { core in
                singleSource(core, web: web)
            }
            if let ideasError {
                Label(ideasError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if web.isInformative {
                DisclosureGroup {
                    VStack(spacing: 6) {
                        ForEach(web.reports) { report in
                            HStack(spacing: 10) {
                                Text("\(report.number).").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
                                Text(report.scene.title).font(.callout).lineLimit(1)
                                Spacer(minLength: 8)
                                StrengthBadge(strength: report.strength, ways: report.ways.count)
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Caminos hasta cada escena").font(.callout.weight(.medium))
                }
                .tint(tint)
            }
        }
        .card()
    }

    private func verdict(_ web: ClueWeb) -> String {
        let weak = web.isInformative ? web.weak.count : 0, core = web.singleSourceCore.count
        if !web.isInformative && core == 0 { return "Sin datos para revisarla todavía" }
        if weak == 0 && core == 0 { return "Sólida: a cada escena llevan varios caminos." }
        var parts: [String] = []
        if weak > 0 { parts.append(weak == 1 ? "1 escena con un camino o ninguno" : "\(weak) escenas con un camino o ninguno") }
        if core > 0 { parts.append(core == 1 ? "1 pista clave en un solo sitio" : "\(core) pistas clave en un solo sitio") }
        return parts.joined(separator: " · ")
    }

    // MARK: Escenas débiles

    private func weakScene(_ report: ClueWeb.SceneReport, web: ClueWeb) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(report.number). \(report.scene.title)").font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                StrengthBadge(strength: report.strength, ways: report.ways.count)
            }
            if report.ways.isEmpty {
                Text("Ninguna pista ni conexión lleva aquí: llegarán solo por el orden del guion. Si es un suceso que llega solo (una hora, un ataque), no hace falta más.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(report.ways, id: \.self) { way in
                    Label(description(of: way), systemImage: way.clue == nil ? "arrow.turn.down.right" : "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            let suggestions = (ideas[report.scene.id] ?? []) + web.suggestions(for: report, in: guide)
            ForEach(suggestions) { suggestion in
                SuggestionRow(suggestion: suggestion, place: guide.scene(suggestion.sceneID)?.title ?? "", tint: tint) {
                    adventure.editGuide { $0.add(suggestion) }
                    ideas[report.scene.id]?.removeAll { $0 == suggestion }
                }
            }
            if case .apple(let tier) = AIBackend.current {
                Button {
                    askForIdeas(report.scene, tier: tier)
                } label: {
                    if loadingIdeas == report.scene.id {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Pensando pistas…")
                        }
                    } else {
                        Label("Más ideas con la IA", systemImage: "sparkles")
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .disabled(loadingIdeas != nil)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func description(of way: ClueWeb.Way) -> String {
        switch way.kind {
        case .clue(let clue): "Pista «\(clue.title)», en «\(way.from.title)»"
        case .exit(let condition): "Desde «\(way.from.title)»: \(condition.lowercasedFirst)"
        }
    }

    private func askForIdeas(_ scene: AdventureGuide.Scene, tier: AppleAI.Tier) {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        loadingIdeas = scene.id
        ideasError = nil
        Task {
            do {
                let found = try await AppleAnalyzer.clueIdeas(for: scene, in: guide, system: adventure.system, tier: tier)
                ideas[scene.id] = found
                if found.isEmpty { ideasError = "La IA no ha propuesto nada aprovechable para «\(scene.title)». Prueba otra vez." }
            } catch {
                ideasError = "La IA no ha podido proponer pistas: \(error.localizedDescription)"
            }
            loadingIdeas = nil
        }
        #endif
    }

    // MARK: Pistas clave en un solo sitio

    private func singleSource(_ core: ClueWeb.CoreReport, web: ClueWeb) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("«\(core.clue.title)»").font(.callout.weight(.semibold))
                Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange)
            }
            Text("Es clave y solo se consigue en «\(core.source.title)». Si se la saltan, se pierde.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 8) {
                ForEach(web.otherSources(for: core, in: guide)) { scene in
                    Button("Ponerla también en «\(scene.title)»", systemImage: "plus") {
                        adventure.editGuide { $0.offer(core.clue.id, inScene: scene.id) }
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(tint)
        }
        .padding(12)
        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct SuggestionRow: View {
    let suggestion: ClueWeb.Suggestion
    let place: String
    let tint: Color
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lightbulb").foregroundStyle(Color.amber).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.title).font(.callout.weight(.medium))
                Text(suggestion.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !place.isEmpty {
                    Label("En «\(place)»", systemImage: "mappin.and.ellipse").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 4)
            Button("Añadir", action: onAdd)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(tint)
        }
    }
}

/// Cuántos caminos llevan a una escena, con el color de lo sólida que es.
struct StrengthBadge: View {
    let strength: ClueWeb.Strength
    let ways: Int

    var body: some View {
        Label(ways == 1 ? "1 camino" : "\(ways) caminos", systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
            .help(strength.label)
    }

    private var symbol: String {
        switch strength {
        case .none: "xmark.circle.fill"
        case .fragile: "exclamationmark.triangle.fill"
        case .fair: "checkmark.circle"
        case .solid: "checkmark.circle.fill"
        }
    }

    private var color: Color {
        switch strength {
        case .none: .red
        case .fragile: .orange
        case .fair: .teal
        case .solid: .green
        }
    }
}

/// Resumen de una línea para la portada de la aventura (si hay algo que decir).
struct InvestigationSummary: View {
    let guide: AdventureGuide
    let onOpen: () -> Void

    var body: some View {
        let web = ClueWeb(guide)
        let weak = (web.isInformative ? web.weak.count : 0) + web.singleSourceCore.count
        if web.isInformative || weak > 0 {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Image(systemName: weak == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(weak == 0 ? Color.green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(weak == 0 ? "Investigación sólida" : "La investigación puede atascarse")
                            .font(.callout.weight(.semibold))
                        Text(weak == 0
                             ? "A cada escena llevan varios caminos."
                             : "\(weak == 1 ? "1 punto débil" : "\(weak) puntos débiles"). Míralo en «Pistas» y refuérzalo con un toque.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .card(padding: 14)
        }
    }
}
