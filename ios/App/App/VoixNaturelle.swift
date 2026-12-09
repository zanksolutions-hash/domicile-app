import AVFoundation
import Foundation
import SherpaOnnx

/// Voix naturelle fournie avec l'appli (Supertonic 3, moteur sherpa-onnx) : calculée sur le téléphone,
/// aucun texte envoyé, marche sans réseau, écran éteint et sur CarPlay. Rien à installer par le soignant.
/// Les fichiers du modèle sont dans le dossier « voix » de l'appli (posés à la compilation).
/// Si la voix n'est pas prête à temps ou échoue, `repli` est appelé : la voix d'Apple prend le relais.
final class VoixNaturelle: NSObject, AVAudioPlayerDelegate {
    static let shared = VoixNaturelle()

    /// « femme » ou « homme », choisi dans les réglages de l'appli et gardé sur l'appareil
    static var genre: String {
        get { UserDefaults.standard.string(forKey: "domicile-voix-genre") == "homme" ? "homme" : "femme" }
        set { UserDefaults.standard.set(newValue == "homme" ? "homme" : "femme", forKey: "domicile-voix-genre") }
    }
    /// numéros des voix dans voice.bin : F1 à F5 (0 à 4), puis M1 à M5 (5 à 9)
    private static let locuteur = ["femme": 0, "homme": 5]
    /// délai au-delà duquel une consigne passe par la voix d'Apple plutôt que d'arriver trop tard
    private static let delaiMax: TimeInterval = 3

    private let file = DispatchQueue(label: "be.zanksolutions.domicile.voix", qos: .userInitiated)
    private let verrou = NSLock()
    // file d'attente uniquement
    private var tts: SherpaOnnxOfflineTtsWrapper?
    private var memo: [String: Data] = [:]
    private var ordre: [String] = []
    // protégés par le verrou
    private var enEchec = false
    private var dernier = 0
    // fil principal uniquement
    private var attente = 0
    private var lecteur: AVAudioPlayer?
    private var fin: (() -> Void)?

    private var dossier: URL? {
        guard let d = Bundle.main.resourceURL?.appendingPathComponent("voix"),
              FileManager.default.fileExists(atPath: d.appendingPathComponent("vocoder.int8.onnx").path) else { return nil }
        return d
    }

    var disponible: Bool {
        verrou.lock(); defer { verrou.unlock() }
        return !enEchec && dossier != nil
    }

    /// Charge le modèle à l'avance (au début d'un guidage) pour que la première consigne ne tarde pas.
    func preparer() {
        file.async { _ = self.moteur() }
    }

    /// Calcule une phrase à l'avance sans la dire.
    func preparer(_ texte: String) {
        let genre = VoixNaturelle.genre
        file.async { _ = self.son(texte, genre) }
    }

    private func moteur() -> SherpaOnnxOfflineTtsWrapper? {
        if let t = tts { return t }
        verrou.lock(); let rate = enEchec; verrou.unlock()
        if rate { return nil }
        guard let d = dossier else { echec(); return nil }
        func f(_ n: String) -> String { d.appendingPathComponent(n).path }
        let s = sherpaOnnxOfflineTtsSupertonicModelConfig(
            durationPredictor: f("duration_predictor.int8.onnx"),
            textEncoder: f("text_encoder.int8.onnx"),
            vectorEstimator: f("vector_estimator.int8.onnx"),
            vocoder: f("vocoder.int8.onnx"),
            ttsJson: f("tts.json"),
            unicodeIndexer: f("unicode_indexer.bin"),
            voiceStyle: f("voice.bin"))
        let m = sherpaOnnxOfflineTtsModelConfig(numThreads: 2, supertonic: s)
        var c = sherpaOnnxOfflineTtsConfig(model: m)
        let t = SherpaOnnxOfflineTtsWrapper(config: &c)
        guard t.tts != nil else { echec(); return nil }
        tts = t
        return t
    }

    private func echec() {
        verrou.lock(); enEchec = true; verrou.unlock()
    }

    /// Son d'une phrase (WAV en mémoire), gardé pour les consignes répétées.
    private func son(_ texte: String, _ genre: String) -> Data? {
        let cle = genre + "|" + texte
        if let d = memo[cle] { return d }
        guard let t = moteur() else { return nil }
        var g = SherpaOnnxGenerationConfigSwift()
        g.sid = VoixNaturelle.locuteur[genre] ?? 0
        g.numSteps = 5
        g.speed = 1.05
        g.extra = ["lang": "fr"]
        let a = t.generateWithConfig(text: texte, config: g, callback: nil, arg: nil)
        let e = a.samples
        guard !e.isEmpty, a.sampleRate > 0 else { return nil }
        let d = VoixNaturelle.wav(e, Int(a.sampleRate))
        memo[cle] = d
        ordre.append(cle)
        if ordre.count > 40 { memo[ordre.removeFirst()] = nil }
        return d
    }

    /// Dit la phrase. `repli` si la voix naturelle ne peut pas (ou pas à temps), `fin` quand elle a fini de parler.
    func dire(_ texte: String, repli: @escaping () -> Void, fin: @escaping () -> Void) {
        arreter()
        guard disponible else { repli(); return }
        verrou.lock(); dernier += 1; let j = dernier; verrou.unlock()
        attente = j
        let genre = VoixNaturelle.genre
        DispatchQueue.main.asyncAfter(deadline: .now() + VoixNaturelle.delaiMax) { [weak self] in
            guard let self = self, self.attente == j else { return }
            self.attente = 0
            repli()
        }
        file.async {
            self.verrou.lock(); let perime = self.dernier != j; self.verrou.unlock()
            let d = perime ? nil : self.son(texte, genre)
            DispatchQueue.main.async {
                guard self.attente == j else { return }   // dépassée, remplacée ou coupée
                self.attente = 0
                guard let d = d, let p = try? AVAudioPlayer(data: d) else { repli(); return }
                p.delegate = self
                p.volume = 1
                self.lecteur = p
                self.fin = fin
                if !p.play() {
                    self.lecteur = nil
                    self.fin = nil
                    repli()
                }
            }
        }
    }

    private func arreter() {
        attente = 0
        lecteur?.stop()
        lecteur = nil
        fin = nil
    }

    func taire() {
        verrou.lock(); dernier += 1; verrou.unlock()
        arreter()
    }

    var parle: Bool { lecteur?.isPlaying == true || attente != 0 }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === lecteur else { return }
        let f = fin
        lecteur = nil
        fin = nil
        f?()
    }

    /// WAV mono 16 bits à partir des échantillons (-1…1).
    private static func wav(_ e: [Float], _ hz: Int) -> Data {
        var d = Data(capacity: 44 + e.count * 2)
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + e.count * 2)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(hz); u32(hz * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(e.count * 2)
        var pcm = [Int16](repeating: 0, count: e.count)
        for i in 0..<e.count { pcm[i] = Int16(max(-1, min(1, e[i])) * 32767).littleEndian }
        pcm.withUnsafeBufferPointer { d.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: e.count * 2)) }
        return d
    }
}
