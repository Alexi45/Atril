import Foundation
import Observation

/// Lleva los análisis en curso para que sobrevivan a la navegación entre aventuras.
///
/// Al importar, la guía básica (heurística) aparece al instante; si hay IA disponible, se
/// sustituye después por la que prepara la IA, sin que el máster tenga que esperar.
@MainActor
@Observable
final class AnalysisCenter {
    struct Job {
        var startedAt = Date()
        var backend: AIBackend
        var phase = "Preparando…"
        var done = 0
        var total = 0
        /// Para Claude: escenas detectadas mientras llega la respuesta.
        var scenesFound = 0

        var fraction: Double? { total > 0 ? Double(done) / Double(total) : nil }
    }

    private(set) var jobs: [UUID: Job] = [:]
    private(set) var errors: [UUID: String] = [:]
    /// Aventuras con un análisis de IA en marcha. Aparte de `jobs`, que cambia con cada paso del
    /// progreso: la lista de aventuras solo depende de esto y no se repinta a cada paso.
    private(set) var running: Set<UUID> = []
    /// Aventuras cuya guía básica se está calculando.
    private(set) var organizing: Set<UUID> = []
    private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Cuándo se puso la guía de cada aventura, para no pisarla con una básica que empezó antes.
    private var appliedAt: [UUID: Date] = [:]

    func isRunning(_ adventure: Adventure) -> Bool { running.contains(adventure.id) }
    func isOrganizing(_ adventure: Adventure) -> Bool { organizing.contains(adventure.id) }
    func job(for adventure: Adventure) -> Job? { jobs[adventure.id] }
    func error(for adventure: Adventure) -> String? { errors[adventure.id] }

    /// Guía básica, sin modelo. Se calcula fuera del hilo principal: en un guion largo lleva
    /// unas décimas y la interfaz no debe pararse.
    func organizeBasic(_ adventure: Adventure) {
        let id = adventure.id
        let script = adventure.script
        let system = adventure.system
        let requestedAt = Date()
        organizing.insert(id)
        Task { [weak self] in
            let guide = await Task.detached(priority: .userInitiated) {
                HeuristicAnalyzer.analyze(script: script, system: system)
            }.value
            guard let self else { return }
            self.organizing.remove(id)
            // Si mientras tanto cambió el guion o llegó otra guía, esta ya no vale.
            guard adventure.script == script, (self.appliedAt[id] ?? .distantPast) < requestedAt else { return }
            self.apply(guide, engine: "basic", to: adventure)
        }
    }

    /// Prepara la guía con el mejor motor disponible (o el indicado).
    func start(_ adventure: Adventure, backend: AIBackend = .current) {
        let id = adventure.id
        guard jobs[id] == nil else { return }
        errors[id] = nil
        guard backend != .basic else {
            organizeBasic(adventure)
            return
        }
        if adventure.guideData == nil { organizeBasic(adventure) }
        jobs[id] = Job(backend: backend)
        running.insert(id)
        // Un análisis largo no debe interrumpirse porque se apague la pantalla.
        KeepAwake.acquire()
        let title = adventure.title
        let script = adventure.script
        let system = adventure.system
        let startedAt = Date()

        tasks[id] = Task { [weak self] in
            do {
                switch backend {
                case .claude:
                    let guide = try await TutorService.analyze(title: title, script: script, system: system) { count in
                        self?.jobs[id]?.scenesFound = count
                        self?.jobs[id]?.phase = count == 0 ? "Claude está leyendo el guion…" : "\(count) escenas preparadas"
                    }
                    self?.finish(guide, engine: "claude", adventure: adventure, startedAt: startedAt)
                case .apple(let tier):
                    try await self?.runApple(adventure, title: title, script: script, system: system, tier: tier, startedAt: startedAt)
                case .basic:
                    break
                }
            } catch is CancellationError {
            } catch {
                self?.errors[id] = error.localizedDescription
            }
            self?.jobs[id] = nil
            self?.running.remove(id)
            self?.tasks[id] = nil
            KeepAwake.release()
        }
    }

    private func runApple(_ adventure: Adventure, title: String, script: String, system: GameSystem, tier: AppleAI.Tier, startedAt: Date) async throws {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, macOS 26.0, *) else { throw AppleAI.Failure.unavailable }
        let id = adventure.id
        do {
            var guide = try await AppleAnalyzer.analyze(title: title, script: script, system: system, tier: tier) { [weak self] progress in
                self?.jobs[id]?.phase = progress.phase
                self?.jobs[id]?.done = progress.done
                self?.jobs[id]?.total = progress.total
            }
            // Si la IA se ha saltado buena parte de las escenas, se quedan las de la guía básica
            // y de la IA solo se aprovecha la visión de conjunto.
            let basic = await Task.detached(priority: .userInitiated) { HeuristicAnalyzer.analyze(script: script, system: system) }.value
            if Double(guide.scenes.count) < Double(basic.scenes.count) * 0.75 {
                var hybrid = basic
                hybrid.premise = guide.premise.isEmpty ? basic.premise : guide.premise
                hybrid.truth = guide.truth.isEmpty ? basic.truth : guide.truth
                hybrid.hook = guide.hook.isEmpty ? basic.hook : guide.hook
                hybrid.tone = guide.tone
                hybrid.prep = guide.prep.isEmpty ? basic.prep : guide.prep
                hybrid.endings = guide.endings.isEmpty ? basic.endings : guide.endings
                guide = hybrid
            }
            finish(guide, engine: tier.rawValue, adventure: adventure, startedAt: startedAt)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // La nube privada no siempre responde: se repite en el dispositivo.
            guard tier == .cloud, AppleAI.status.tiers.contains(.onDevice) else { throw error }
            jobs[id]?.backend = .apple(.onDevice)
            try await runApple(adventure, title: title, script: script, system: system, tier: .onDevice, startedAt: startedAt)
        }
        #else
        throw AppleAI.Failure.unavailable
        #endif
    }

    func cancel(_ adventure: Adventure) {
        tasks[adventure.id]?.cancel()
    }

    /// Si el máster editó la guía mientras la IA trabajaba, no se la pisa: queda pendiente
    /// de que decida con cuál se queda.
    private func finish(_ guide: AdventureGuide, engine: String, adventure: Adventure, startedAt: Date) {
        if let edited = adventure.guideEditedAt, edited > startedAt {
            adventure.pendingGuideData = try? JSONEncoder().encode(guide)
            adventure.pendingGuideEngine = engine
        } else {
            apply(guide, engine: engine, to: adventure)
        }
    }

    /// El máster prefiere la guía que terminó la IA.
    func acceptPendingGuide(of adventure: Adventure) {
        if let data = adventure.pendingGuideData, let guide = try? JSONDecoder().decode(AdventureGuide.self, from: data) {
            apply(guide, engine: adventure.pendingGuideEngine ?? "onDevice", to: adventure)
        }
        discardPendingGuide(of: adventure)
    }

    func discardPendingGuide(of adventure: Adventure) {
        adventure.pendingGuideData = nil
        adventure.pendingGuideEngine = nil
    }

    /// Sustituye la guía y recoloca las sesiones en las escenas equivalentes de la nueva.
    private func apply(_ guide: AdventureGuide, engine: String, to adventure: Adventure) {
        appliedAt[adventure.id] = .now
        let old = adventure.guide
        adventure.guide = guide
        adventure.guideEngine = engine
        adventure.guideEditedAt = nil
        func remap(_ id: String?) -> String? {
            guard let id, let title = old?.scene(id)?.title else { return nil }
            return guide.scenes.first { Prose.matches($0.title, title) }?.id
        }
        func remapClue(_ id: String) -> String? {
            guard let title = old?.clue(id)?.title else { return nil }
            return guide.clues.first { Prose.matches($0.title, title) }?.id
        }
        for sketch in adventure.sketches {
            let title = old?.scene(sketch.sceneID)?.title ?? sketch.sceneTitle
            if let scene = guide.scenes.first(where: { Prose.matches($0.title, title) }) {
                sketch.sceneID = scene.id
                sketch.sceneTitle = scene.title
            }
        }
        for session in adventure.sessions {
            session.currentSceneID = remap(session.currentSceneID) ?? guide.scenes.first?.id
            session.visitedSceneIDs = session.visitedSceneIDs.compactMap(remap)
            session.foundClueIDs = session.foundClueIDs.compactMap(remapClue)
        }
    }
}
