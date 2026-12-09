import AVFoundation
import CryptoKit
import Foundation
import Network
import SherpaOnnx

/// Voix naturelle de l'appli (Supertonic 3, moteur sherpa-onnx) : calculée sur le téléphone,
/// aucun texte envoyé, marche sans réseau, écran éteint et sur CarPlay. Rien à régler par le soignant.
/// Les fichiers du modèle (145 Mo) sont téléchargés une fois au premier lancement, vérifiés (SHA-256)
/// et gardés dans Application Support. Tant qu'ils manquent, ou si la voix n'est pas prête à temps,
/// `repli` est appelé : la voix d'Apple prend le relais.
final class VoixNaturelle: NSObject, AVAudioPlayerDelegate, URLSessionDownloadDelegate {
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

    // MARK: Téléchargement

    /// fichiers publiés une fois pour toutes (workflow « Voix ») avec leur liste voix.json
    private static let source = "https://github.com/zanksolutions-hash/domicile-app/releases/download/voix-1/"
    private struct Fichier: Decodable { let nom: String; let taille: Int; let sha256: String }
    private struct Liste: Decodable { let fichiers: [Fichier] }

    /// « absente », « telechargement », « prete » ou « erreur » (fil principal)
    private(set) var etat = "absente"
    private(set) var pct = 0
    /// vrai en données mobiles (le téléchargement attend alors l'accord du soignant)
    private(set) var mobile = false
    var surEtat: ((String, Int) -> Void)?
    private let reseau = NWPathMonitor()
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: OperationQueue())
    private var aFaire: [Fichier] = []
    private var total = 1
    private var faits = 0

    private static var dossierVoix: URL {
        let b = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return b.appendingPathComponent("voix-1", isDirectory: true)
    }
    private static var temoin: URL { dossierVoix.appendingPathComponent("complet") }

    private override init() {
        super.init()
        if FileManager.default.fileExists(atPath: VoixNaturelle.temoin.path) { etat = "prete"; pct = 100 }
        reseau.pathUpdateHandler = { [weak self] p in
            let cher = p.isExpensive
            DispatchQueue.main.async { self?.mobile = cher }
        }
        reseau.start(queue: DispatchQueue.global(qos: .utility))
    }

    private func maj(_ e: String, _ p: Int) {
        etat = e
        pct = p
        surEtat?(e, p)
    }

    /// Lance (ou reprend) le téléchargement : les fichiers déjà reçus et vérifiés sont gardés.
    func telecharger() {
        guard etat != "prete", etat != "telechargement" else { return }
        maj("telechargement", 0)
        var d = VoixNaturelle.dossierVoix
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        guard let u = URL(string: VoixNaturelle.source + "voix.json") else { maj("erreur", 0); return }
        URLSession.shared.dataTask(with: u) { [weak self] data, rep, _ in
            let l = (rep as? HTTPURLResponse)?.statusCode == 200 ? data.flatMap { try? JSONDecoder().decode(Liste.self, from: $0) } : nil
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let l = l, !l.fichiers.isEmpty else { self.maj("erreur", 0); return }
                self.aFaire = l.fichiers
                self.total = max(1, l.fichiers.reduce(0) { $0 + $1.taille })
                self.faits = 0
                self.suivant()
            }
        }.resume()
    }

    private func suivant() {
        let fm = FileManager.default
        while let f = aFaire.first {
            let taille = (try? fm.attributesOfItem(atPath: VoixNaturelle.dossierVoix.appendingPathComponent(f.nom).path))?[.size] as? Int
            guard taille == f.taille else { break }
            faits += f.taille
            aFaire.removeFirst()
        }
        guard let f = aFaire.first, let u = URL(string: VoixNaturelle.source + f.nom) else {
            if aFaire.isEmpty {
                fm.createFile(atPath: VoixNaturelle.temoin.path, contents: Data())
                verrou.lock(); enEchec = false; verrou.unlock()
                maj("prete", 100)
                preparer()
            } else {
                maj("erreur", pct)
            }
            return
        }
        maj("telechargement", min(99, faits * 100 / total))
        session.downloadTask(with: u).resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        DispatchQueue.main.async {
            guard self.etat == "telechargement" else { return }
            let p = min(99, (self.faits + Int(totalBytesWritten)) * 100 / self.total)
            if p != self.pct { self.maj("telechargement", p) }
        }
    }

    /// Fichier reçu : vérifié (taille et SHA-256) puis rangé, avant que iOS n'efface le temporaire.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let nom = downloadTask.originalRequest?.url?.lastPathComponent ?? ""
        var bon = false
        var attendu: Fichier?
        DispatchQueue.main.sync { attendu = self.aFaire.first }
        if let f = attendu, f.nom == nom, (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
           VoixNaturelle.sha256(location) == f.sha256.lowercased() {
            let cible = VoixNaturelle.dossierVoix.appendingPathComponent(f.nom)
            try? FileManager.default.removeItem(at: cible)
            bon = (try? FileManager.default.moveItem(at: location, to: cible)) != nil
        }
        DispatchQueue.main.async {
            guard self.etat == "telechargement" else { return }
            if bon { self.suivant() } else { self.maj("erreur", self.pct) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil else { return }
        DispatchQueue.main.async { if self.etat == "telechargement" { self.maj("erreur", self.pct) } }
    }

    private static func sha256(_ u: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: u) else { return "" }
        defer { try? h.close() }
        var s = SHA256()
        while true {
            let d = h.readData(ofLength: 1 << 20)
            if d.isEmpty { break }
            s.update(data: d)
        }
        return s.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Synthèse

    private var dossier: URL? {
        FileManager.default.fileExists(atPath: VoixNaturelle.temoin.path) ? VoixNaturelle.dossierVoix : nil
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
