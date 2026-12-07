#if DEBUG
import Foundation

/// Diagnóstico de la IA integrada: `Atril -probeAI` analiza la aventura de ejemplo con cada
/// modelo disponible, hace una pregunta al tutor e imprime tiempos y resultados.
enum AIProbe {
    @MainActor
    static func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let status = AppleAI.status
        print("== Estado: \(status.tiers.map(\.rawValue)) · \(status.unavailableReason ?? "ok")")
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, macOS 26.0, *) else { return }
        let requested = ProcessInfo.processInfo.environment["PROBE_TIERS"]?.split(separator: ",").compactMap { AppleAI.Tier(rawValue: String($0)) }
        // `PROBE_CLUES=1`: pide ideas de pistas para las escenas débiles del ejemplo.
        if ProcessInfo.processInfo.environment["PROBE_CLUES"] != nil, let tier = (requested ?? status.tiers).first {
            let guide = SampleAdventure.guide
            for report in ClueWeb(guide).weak {
                let start = Date()
                do {
                    let ideas = try await AppleAnalyzer.clueIdeas(for: report.scene, in: guide, system: .cthulhu, tier: tier)
                    print("== Ideas para «\(report.scene.title)» en \(Int(Date().timeIntervalSince(start))) s")
                    for idea in ideas {
                        print("   + \(idea.title) | \(idea.detail) | en \(guide.scene(idea.sceneID)?.title ?? idea.sceneID)")
                    }
                } catch {
                    print("== Ideas para «\(report.scene.title)»: ERROR \(error)")
                }
            }
            return
        }
        // `PROBE_PARALLEL=1`: mide si preparar varias escenas a la vez acaba antes.
        if ProcessInfo.processInfo.environment["PROBE_PARALLEL"] != nil, let tier = (requested ?? status.tiers).first {
            await parallelExperiment(tier: tier)
            return
        }
        for tier in requested ?? status.tiers {
            let start = Date()
            do {
                // `PROBE_PDF=ruta` prueba con un PDF real (dentro del contenedor de la app) en vez del ejemplo.
                var title = SampleAdventure.title
                var script = SampleAdventure.script
                if let path = ProcessInfo.processInfo.environment["PROBE_PDF"] {
                    script = try await ScriptImporter.load(URL(fileURLWithPath: path))
                    title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                }
                let guide = try await AppleAnalyzer.analyze(
                    title: title, script: script, system: .cthulhu, tier: tier
                ) { progress in print("   [\(tier.rawValue)] \(progress.phase)") }
                print("== \(tier.rawValue): guía en \(Int(Date().timeIntervalSince(start))) s")
                print("   premisa: \(guide.premise.truncated(words: 40))")
                print("   verdad: \(guide.truth.truncated(words: 40))")
                for scene in guide.scenes {
                    print("   · \(scene.id) \(scene.title) | PNJ \(scene.npcIDs.compactMap { guide.npc($0)?.name }) | tiradas \(scene.checks.map(\.skill))")
                    print("       resumen: \(scene.summary)")
                    print("       pistas: \(guide.clues(in: scene).map(\.title))")
                    for tip in scene.tips { print("       consejo: \(tip)") }
                    print("       si se atascan: \(scene.ifStuck)")
                }
                for npc in guide.npcs {
                    print("   PNJ \(npc.name): \(npc.role) | quiere: \(npc.motivation) | oculta: \(npc.secret) | voz: \(npc.voice)")
                }
                print("   pistas clave: \(guide.clues.filter(\.isCore).map(\.title))")

                let state = TutorPrompts.TableState(
                    system: .cthulhu, guide: guide, playTime: 3000, currentSceneID: guide.scenes.dropFirst(3).first?.id,
                    visitedSceneIDs: guide.scenes.prefix(3).map(\.id), foundClueIDs: [], players: [], notes: [
                        SessionNote(playTime: 2800, text: "No han pasado por la parroquia; van directos al faro."),
                    ]
                )
                let table = TableSnapshot(title: title, system: .cthulhu, guide: guide, state: state,
                                          index: ScriptIndex(script: script), recent: [])
                let question = ProcessInfo.processInfo.environment["PROBE_QUESTION"]
                    ?? "Están atascados delante de la lente y no saben qué significa el signo. ¿Qué hago?"
                let prompt = TutorContext.prompt(question: question, table: table, passages: AppleAI.passageCount(for: tier), generous: tier == .cloud)
                let askStart = Date()
                var answer = ""
                for try await text in AppleTutor.answer(prompt: prompt, system: .cthulhu, tier: tier) { answer = text }
                print("== \(tier.rawValue): tutor en \(Int(Date().timeIntervalSince(askStart))) s\n\(answer)\n")
            } catch {
                print("== \(tier.rawValue): ERROR \(error)")
            }
        }
        #endif
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    @MainActor
    static func parallelExperiment(tier: AppleAI.Tier) async {
        let basic = HeuristicAnalyzer.drafts(script: SampleAdventure.script, system: .cthulhu)
        let names = basic.characters.map(\.name).joined(separator: ", ")
        let background = basic.overview.truth.truncated(words: 90)
        let prompts = zip(basic.scenes, basic.bodies).map { chunk, body in
            AppleAnalyzer.enrichmentPrompt(title: chunk.scenes.first?.title ?? "", body: body, background: background,
                                           names: names, wordLimit: 550)
        }
        // La primera petición carga el modelo: no cuenta.
        _ = try? await AppleAnalyzer.enrichment(prompt: prompts[0], system: .cthulhu, tier: tier)
        for width in [1, 2, 3, 6] {
            let start = Date()
            var errors: [String] = []
            await withTaskGroup(of: String?.self) { group in
                var next = 0, running = 0
                while next < prompts.count || running > 0 {
                    while running < width, next < prompts.count {
                        let prompt = prompts[next]
                        next += 1
                        running += 1
                        group.addTask {
                            do {
                                _ = try await AppleAnalyzer.enrichment(prompt: prompt, system: .cthulhu, tier: tier)
                                return nil
                            } catch {
                                return "\(error)"
                            }
                        }
                    }
                    if let result = await group.next() {
                        running -= 1
                        if let result { errors.append(result) }
                    }
                }
            }
            print("== \(width) a la vez: \(prompts.count) escenas en \(String(format: "%.1f", Date().timeIntervalSince(start))) s, errores: \(errors)")
        }
    }
    #endif
}
#endif
